import Dispatch
@testable import GPT
import Testing

@Suite("RetryAdviser Tests")
struct RetryAdviserTests {
    @Test("BackOffPolicy simple delay")
    func testSimpleBackOffPolicy() {
        let policy = RetryAdviser.BackOffPolicy.simple(delay: 1000)
        #expect(policy.delay(1) == 1000)
        #expect(policy.delay(5) == 1000)
    }

    @Test("BackOffPolicy exponential delay")
    func testExponentialBackOffPolicy() {
        let policy = RetryAdviser.BackOffPolicy.exponential(delay: 100, maxDelay: 10000, multiplier: 2)
        #expect(policy.delay(0) == 0)
        #expect(policy.delay(1) == 100)
        #expect(policy.delay(2) == 200)
        #expect(policy.delay(3) == 400)
        #expect(policy.delay(10) == 10000)
    }

    @Test("Default exponential backoff stays capped at large failure counts")
    func testExponentialBackOffCapsLargeCounts() {
        let policy = RetryAdviser.Strategy().backOff
        let cap: UInt64 = 600_000_000_000
        for count: UInt in [14, 38, 39, 65, 1025, .max] {
            #expect(policy.delay(count) == cap)
        }
    }

    @Test("Exponential backoff handles UInt64 limits and zero delays")
    func testExponentialBackOffIntegerLimits() {
        let policy = RetryAdviser.BackOffPolicy.exponential(
            delay: .max, maxDelay: .max, multiplier: 2)
        #expect(policy.delay(0) == 0)
        #expect(policy.delay(1) == .max)
        #expect(policy.delay(2) == .max)
        #expect(policy.delay(.max) == .max)
        let zero = RetryAdviser.BackOffPolicy.exponential(
            delay: 0, maxDelay: .max, multiplier: 2)
        #expect(zero.delay(.max) == 0)
        let zeroCap = RetryAdviser.BackOffPolicy.exponential(
            delay: .max, maxDelay: 0, multiplier: 2)
        #expect(zeroCap.delay(.max) == 0)
    }

    @Test("Exponential backoff cannot trap on nonfinite or negative factors")
    func testExponentialBackOffInvalidFactors() {
        for multiplier in [Double.infinity, Double.nan, -2] {
            let policy = RetryAdviser.BackOffPolicy.exponential(
                delay: 100, maxDelay: 10000, multiplier: multiplier)
            #expect(policy.delay(2) == 10000)
        }
    }

    @Test("Exponential backoff preserves truncation of fractional factors")
    func testExponentialBackOffFractionalFactors() {
        let policy = RetryAdviser.BackOffPolicy.exponential(
            delay: 100, maxDelay: 10000, multiplier: 1.5)
        #expect(policy.delay(2) == 100)
        #expect(policy.delay(3) == 200)
        let decreasing = RetryAdviser.BackOffPolicy.exponential(
            delay: 100, maxDelay: 10000, multiplier: 0.5)
        #expect(decreasing.delay(2) == 0)
    }

    @Test("Consecutive HTTP failures stay capped and success resets the advice")
    func testConsecutiveFailuresStayCapped() {
        let adviser = RetryAdviser()
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: LLMProviderConfiguration(
                type: .OpenAI, name: "Test", apiKey: "test-key",
                apiURL: "https://api.test.invalid"))
        let context = RetryAdviser.Context(current: model, errors: [:])
        let error = RuntimeError.httpError(.serviceUnavailable, "Unavailable")
        for _ in 0..<1024 {
            #expect(adviser.retry(context, error: error) == nil)
        }
        let advice = adviser.cached.withLock { $0[model] }
        if case .wait(_, let count, let delay) = advice {
            #expect(count == 1024)
            #expect(delay == 600_000_000_000)
        } else {
            Issue.record("Expected capped wait advice")
        }
        #expect(adviser.skip(context))
        adviser.cleanCache(model: model)
        #expect(!adviser.skip(context))
        #expect(adviser.retry(context, error: error) == nil)
        if case .wait(_, let count, let delay) = adviser.cached.withLock({ $0[model] }) {
            #expect(count == 1)
            #expect(delay == 100_000_000)
        } else {
            Issue.record("Expected reset wait advice")
        }
    }

    @Test("Maximum cached failure count saturates without wrapping")
    func testMaximumFailureCount() {
        let adviser = RetryAdviser()
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: LLMProviderConfiguration(
                type: .OpenAI, name: "Test", apiKey: "test-key",
                apiURL: "https://api.test.invalid"))
        adviser.cached.withLock { $0[model] = .wait(base: 0, count: .max, delay: 0) }
        let context = RetryAdviser.Context(current: model, errors: [:])
        #expect(adviser.retry(context, error: RuntimeError.unknown) == nil)
        if case .wait(_, let count, let delay) = adviser.cached.withLock({ $0[model] }) {
            #expect(count == .max)
            #expect(delay == 600_000_000_000)
        } else {
            Issue.record("Expected capped wait advice")
        }
    }

    @Test("A maximum wait interval does not overflow the skip deadline")
    func testMaximumWaitInterval() {
        let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: .max)))
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: LLMProviderConfiguration(
                type: .OpenAI, name: "Test", apiKey: "test-key",
                apiURL: "https://api.test.invalid"))
        let context = RetryAdviser.Context(current: model, errors: [:])
        #expect(adviser.retry(context, error: RuntimeError.unknown) == nil)
        #expect(adviser.skip(context))
    }

    @Test("BackOffPolicy exponential delay with multiplier 2")
    func testExponentialBackOffPolicyWithMultiplier1() {
        let policy = RetryAdviser.BackOffPolicy.exponential(delay: 100, maxDelay: 10000, multiplier: 2)
        #expect(policy.delay(0) == 0)
        #expect(policy.delay(1) == 100)
        #expect(policy.delay(2) == 200)
        #expect(policy.delay(3) == 400)
    }

    @Test("Strategy initialization with defaults")
    func testStrategyDefaultInit() {
        let strategy = RetryAdviser.Strategy()
        #expect(strategy.maxAttemptsPerProvider == 3)
        #expect(strategy.preferNextProvider == true)
    }

    @Test("Strategy initialization with custom values")
    func testStrategyCustomInit() {
        let strategy = RetryAdviser.Strategy(
            maxAttemptsPerProvider: 5,
            preferNextProvider: false,
            backOff: .exponential(delay: 200, maxDelay: 5000, multiplier: 3)
        )
        #expect(strategy.maxAttemptsPerProvider == 5)
        #expect(strategy.preferNextProvider == false)
    }

    @Test("RetryAdviser skip without model")
    func testSkipWithoutModel() {
        let adviser = RetryAdviser()
        let context = RetryAdviser.Context(current: nil, errors: [:])
        #expect(adviser.skip(context) == true)
    }

    @Test("RetryAdviser skip with no cached advice")
    func testSkipWithNoCachedAdvice() {
        let adviser = RetryAdviser()
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: provider
        )
        let context = RetryAdviser.Context(current: model, errors: [:])
        #expect(adviser.skip(context) == false)
    }

    @Test("RetryAdviser skip with skip advice")
    func testSkipWithSkipAdvice() {
        let adviser = RetryAdviser()
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: provider
        )

        adviser.cached.withLock { $0[model] = .skip }

        let context = RetryAdviser.Context(current: model, errors: [:])
        #expect(adviser.skip(context) == true)
    }

    @Test("RetryAdviser skip with wait advice (not expired)")
    func testSkipWithWaitAdviceNotExpired() {
        let adviser = RetryAdviser()
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: provider
        )

        let now = DispatchTime.now().uptimeNanoseconds
        adviser.cached.withLock {
            $0[model] = .wait(base: now, count: 1, delay: 1_000_000_000)
        }

        let context = RetryAdviser.Context(current: model, errors: [:])
        #expect(adviser.skip(context) == true)
    }

    @Test("RetryAdviser skip with wait advice (expired)")
    func testSkipWithWaitAdviceExpired() {
        let adviser = RetryAdviser()
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: provider
        )

        let past = DispatchTime.now().uptimeNanoseconds - 2_000_000_000
        adviser.cached.withLock {
            $0[model] = .wait(base: past, count: 1, delay: 1_000_000_000)
        }

        let context = RetryAdviser.Context(current: model, errors: [:])
        #expect(adviser.skip(context) == false)
    }

    @Test("RetryAdviser retry with preferNextProvider")
    func testRetryWithPreferNextProvider() {
        let strategy = RetryAdviser.Strategy(preferNextProvider: true)
        let adviser = RetryAdviser(strategy: strategy)
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: provider
        )
        let context = RetryAdviser.Context(current: model, errors: [:])
        let error = RuntimeError.unknown

        #expect(adviser.retry(context, error: error) == nil)
    }

    @Test("RetryAdviser retry without model")
    func testRetryWithoutModel() {
        let strategy = RetryAdviser.Strategy(preferNextProvider: false)
        let adviser = RetryAdviser(strategy: strategy)
        let context = RetryAdviser.Context(current: nil, errors: [:])
        let error = RuntimeError.unknown

        #expect(adviser.retry(context, error: error) == nil)
    }

    @Test("RetryAdviser retry with skip advice")
    func testRetryWithSkipAdvice() {
        let strategy = RetryAdviser.Strategy(preferNextProvider: false)
        let adviser = RetryAdviser(strategy: strategy)
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: provider
        )

        adviser.cached.withLock { $0[model] = .skip }

        let context = RetryAdviser.Context(current: model, errors: [:])
        let error = RuntimeError.unknown

        #expect(adviser.retry(context, error: error) == nil)
    }

    @Test("RetryAdviser retry with invalidApiURL error")
    func testRetryWithInvalidApiURLError() {
        let strategy = RetryAdviser.Strategy(preferNextProvider: false)
        let adviser = RetryAdviser(strategy: strategy)
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: provider
        )

        adviser.cached.withLock {
            $0[model] = .wait(base: 0, count: 0, delay: 0)
        }

        let context = RetryAdviser.Context(current: model, errors: [:])
        let error = RuntimeError.invalidApiURL("test")

        let result = adviser.retry(context, error: error)
        #expect(result != nil)

        let cachedAdvice = adviser.cached.withLock { $0[model] }
        #expect(cachedAdvice == .skip)
    }

    @Test("RetryAdviser retry with HTTP error")
    func testRetryWithHTTPError() {
        let strategy = RetryAdviser.Strategy(preferNextProvider: false)
        let adviser = RetryAdviser(strategy: strategy)
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: provider
        )

        adviser.cached.withLock {
            $0[model] = .wait(base: 0, count: 0, delay: 0)
        }

        let context = RetryAdviser.Context(current: model, errors: [:])
        let error = RuntimeError.httpError(.internalServerError, "Server error")

        let result = adviser.retry(context, error: error)
        #expect(result != nil)

        let cachedAdvice = adviser.cached.withLock { $0[model] }
        if case .wait(_, let count, _) = cachedAdvice {
            #expect(count == 1)
        } else {
            Issue.record("Expected wait advice")
        }
    }

    @Test("RetryAdviser cleanCache")
    func testCleanCache() {
        let adviser = RetryAdviser()
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let model = LLMModelReference(
            model: LLMModel(name: "test-model"),
            provider: provider
        )

        adviser.cached.withLock { $0[model] = .skip }

        adviser.cleanCache(model: model)

        let cachedAdvice = adviser.cached.withLock { $0[model] }
        #expect(cachedAdvice == nil)
    }

    @Test("RetryAdviser isSkipped reflects initial, active, expired, and per-model state")
    func testIsSkipped() {
        let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: 10_000_000_000)))
        let provider = LLMProviderConfiguration(
            type: .OpenAI,
            name: "Test",
            apiKey: "test-key",
            apiURL: "https://api.test.com"
        )
        let modelA = LLMModelReference(model: LLMModel(name: "model-a"), provider: provider)
        let modelB = LLMModelReference(model: LLMModel(name: "model-b"), provider: provider)

        #expect(!adviser.isSkipped(modelA))
        #expect(!adviser.isSkipped(modelB))

        let contextA = RetryAdviser.Context(current: modelA, errors: [:])
        _ = adviser.retry(contextA, error: RuntimeError.httpError(.serviceUnavailable, nil))
        #expect(adviser.isSkipped(modelA))
        #expect(!adviser.isSkipped(modelB))

        adviser.cached.withLock { $0[modelA] = .skip }
        #expect(adviser.isSkipped(modelA))
        #expect(!adviser.isSkipped(modelB))

        let past = DispatchTime.now().uptimeNanoseconds - 2_000_000_000
        adviser.cached.withLock {
            $0[modelA] = .wait(base: past, count: 1, delay: 1_000_000_000)
        }
        #expect(!adviser.isSkipped(modelA))

        adviser.cleanCache(model: modelA)
        #expect(!adviser.isSkipped(modelA))
    }
}
