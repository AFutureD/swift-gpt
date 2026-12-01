import Foundation
@testable import GPT
import HTTPTypes
import OpenAPIRuntime
import SynchronizationKit
import Testing

private struct StubTransportError: Error, Equatable {}

private final class Signal: Sendable {
    private let state = LazyLockedValue<(Bool, CheckedContinuation<Void, Never>?)>((false, nil))

    func fire() {
        let continuation: CheckedContinuation<Void, Never>? = state.withLock { state in
            state.0 = true
            let pending = state.1
            state.1 = nil
            return pending
        }
        continuation?.resume()
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let alreadyFired: Bool = state.withLock { state in
                if state.0 {
                    return true
                }
                state.1 = continuation
                return false
            }
            if alreadyFired {
                continuation.resume()
            }
        }
    }
}

private final class RecordingTransport: ClientTransport, Sendable {
    typealias Handler = @Sendable (String) async throws -> (HTTPResponse, HTTPBody?)

    let attemptedHosts = LazyLockedValue<[String]>([])
    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func send(
        _: HTTPRequest,
        body _: HTTPBody?,
        baseURL: URL,
        operationID _: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let host = baseURL.host ?? baseURL.absoluteString
        attemptedHosts.withLock { $0.append(host) }
        return try await handler(host)
    }

    var hosts: [String] {
        attemptedHosts.withLock { $0 }
    }
}

private func okChatCompletionResponse(id: String = "resp_ok", content: String = "ok") -> (HTTPResponse, HTTPBody?) {
    let body = """
    {
      "choices": [
        {
          "finish_reason": "stop",
          "index": 0,
          "logprobs": null,
          "message": {
            "annotations": null,
            "audio": null,
            "content": "\(content)",
            "refusal": null,
            "role": "assistant",
            "tool_calls": null
          }
        }
      ],
      "created": 0,
      "id": "\(id)",
      "model": "test-model",
      "object": "chat.completion",
      "service_tier": null,
      "system_fingerprint": null,
      "usage": null
    }
    """
    let response = HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"])
    return (response, HTTPBody(Data(body.utf8)))
}

private func okChatCompletionStreamResponse(id: String = "resp_stream", content: String = "ok") -> (HTTPResponse, HTTPBody?) {
    let chunk = """
    {"choices":[{"delta":{"content":"\(content)","role":"assistant"},"finish_reason":"stop","index":0}],"created":0,"id":"\(id)","model":"test-model","object":"chat.completion.chunk"}
    """
    let sse = "data: \(chunk)\n\ndata: [DONE]\n\n"
    let response = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
    return (response, HTTPBody(Data(sse.utf8)))
}

private func serverErrorResponse() -> (HTTPResponse, HTTPBody?) {
    let response = HTTPResponse(status: .internalServerError, headerFields: [.contentType: "text/plain"])
    return (response, HTTPBody(Data("boom".utf8)))
}

private func makeModel(name: String, host: String) -> LLMModelReference {
    LLMModelReference(
        model: LLMModel(name: name),
        provider: LLMProviderConfiguration(
            type: .OpenAICompatible,
            name: host,
            apiKey: "test-key",
            apiURL: "https://\(host)"
        )
    )
}

@Suite("GPTSession Retry Cancellation Tests")
struct SessionRetryCancellationTests {
    private let model1 = makeModel(name: "model-1", host: "m1.test")
    private let model2 = makeModel(name: "model-2", host: "m2.test")

    private var qualifiedModel: LLMQualifiedModel {
        LLMQualifiedModel(name: "test-qualified", models: [model1, model2])
    }

    private func blockPrompt() -> Prompt {
        Prompt(inputs: [.text("hello")], stream: false)
    }

    private func streamPrompt() -> Prompt {
        Prompt(inputs: [.text("hello")], stream: true)
    }

    private func cachePrompt() -> Prompt {
        Prompt(
            inputs: [
                .text(.init(role: .system, content: "system prefix")),
                .text(.init(role: .user, content: "hello")),
            ],
            stream: false,
            context: .init(cachingPrefixLength: 1)
        )
    }

    @Test("generate rethrows CancellationError without recording failure or trying next model")
    func testGenerateCancellationErrorPassthrough() async throws {
        let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: 60_000_000_000)))
        let transport = RecordingTransport { host in
            if host == "m1.test" {
                throw CancellationError()
            }
            return okChatCompletionResponse()
        }
        let session = GPTSession(client: transport, retryAdviser: adviser)

        await #expect(throws: CancellationError.self) {
            _ = try await session.generate(blockPrompt(), model: qualifiedModel)
        }

        #expect(transport.hosts == ["m1.test"])
        #expect(!adviser.isSkipped(model1))
        #expect(!adviser.isSkipped(model2))
        #expect(adviser.cached.withLock { $0[model1] } == nil)
    }

    @Test("stream rethrows CancellationError without recording failure or trying next model")
    func testStreamCancellationErrorPassthrough() async throws {
        let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: 60_000_000_000)))
        let transport = RecordingTransport { host in
            if host == "m1.test" {
                throw CancellationError()
            }
            return okChatCompletionStreamResponse()
        }
        let session = GPTSession(client: transport, retryAdviser: adviser)

        await #expect(throws: CancellationError.self) {
            _ = try await session.stream(streamPrompt(), model: qualifiedModel)
        }

        #expect(transport.hosts == ["m1.test"])
        #expect(!adviser.isSkipped(model1))
        #expect(!adviser.isSkipped(model2))
        #expect(adviser.cached.withLock { $0[model1] } == nil)
    }

    @Test("prepareCache rethrows CancellationError without recording failure or trying next model")
    func testPrepareCacheCancellationErrorPassthrough() async throws {
        let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: 60_000_000_000)))
        let transport = RecordingTransport { host in
            if host == "m1.test" {
                throw CancellationError()
            }
            return okChatCompletionResponse(id: "resp_cache_2")
        }
        let session = GPTSession(client: transport, retryAdviser: adviser)

        await #expect(throws: CancellationError.self) {
            _ = try await session.prepareCache(for: cachePrompt(), model: qualifiedModel)
        }

        #expect(transport.hosts == ["m1.test"])
        #expect(!adviser.isSkipped(model1))
        #expect(!adviser.isSkipped(model2))
        #expect(adviser.cached.withLock { $0[model1] } == nil)
    }

    @Test("Pre-cancelled task throws CancellationError before attempting any model")
    func testPreCancelledTaskSkipsAllAttempts() async throws {
        let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: 60_000_000_000)))
        let transport = RecordingTransport { _ in
            okChatCompletionResponse()
        }
        let session = GPTSession(client: transport, retryAdviser: adviser)
        let qModel = qualifiedModel
        let prompt = blockPrompt()
        let sPrompt = streamPrompt()
        let cPrompt = cachePrompt()

        let task = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            do {
                _ = try await session.generate(prompt, model: qModel)
                Issue.record("Expected generate to throw CancellationError")
            } catch is CancellationError {}

            do {
                _ = try await session.stream(sPrompt, model: qModel)
                Issue.record("Expected stream to throw CancellationError")
            } catch is CancellationError {}

            do {
                _ = try await session.prepareCache(for: cPrompt, model: qModel)
                Issue.record("Expected prepareCache to throw CancellationError")
            } catch is CancellationError {}
        }
        task.cancel()
        _ = await task.result

        #expect(transport.hosts.isEmpty)
        #expect(adviser.cached.withLock { $0.isEmpty })
    }

    @Test("Non-CancellationError thrown while Task.isCancelled rethrows without recording failure or fallback")
    func testCancelledTaskWithTransportErrorPassthrough() async throws {
        let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: 60_000_000_000)))
        let started = Signal()
        let transport = RecordingTransport { _ in
            started.fire()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            throw StubTransportError()
        }
        let session = GPTSession(client: transport, retryAdviser: adviser)
        let qModel = qualifiedModel
        let prompt = blockPrompt()

        let task = Task<Void, Error> {
            _ = try await session.generate(prompt, model: qModel)
        }

        await started.wait()
        task.cancel()

        await #expect(throws: StubTransportError.self) {
            try await task.value
        }

        #expect(transport.hosts == ["m1.test"])
        #expect(!adviser.isSkipped(model1))
        #expect(adviser.cached.withLock { $0[model1] } == nil)
    }

    @Test("Cancellation during backoff sleep exits without retrying")
    func testCancellationDuringBackoffSleepExits() async throws {
        let adviser = RetryAdviser(
            strategy: .init(
                maxAttemptsPerProvider: 3,
                preferNextProvider: false,
                backOff: .simple(delay: 10_000_000_000)
            )
        )
        let firstFailed = Signal()
        let transport = RecordingTransport { _ in
            defer { firstFailed.fire() }
            return serverErrorResponse()
        }
        let session = GPTSession(client: transport, retryAdviser: adviser)
        let qModel = qualifiedModel
        let prompt = blockPrompt()

        let task = Task<Void, Error> {
            _ = try await session.generate(prompt, model: qModel)
        }

        await firstFailed.wait()
        try await Task.sleep(nanoseconds: 30_000_000)
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }

        #expect(transport.hosts == ["m1.test"])
    }

    @Test("Real errors still record failure and fall back in generate, stream, and prepareCache")
    func testNonCancellationErrorsRecordFailureAndFallBack() async throws {
        do {
            let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: 60_000_000_000)))
            let transport = RecordingTransport { host in
                host == "m1.test" ? serverErrorResponse() : okChatCompletionResponse(content: "fallback")
            }
            let session = GPTSession(client: transport, retryAdviser: adviser)

            let response = try await session.generate(blockPrompt(), model: qualifiedModel)
            #expect(response.message?.text == "fallback")
            #expect(transport.hosts == ["m1.test", "m2.test"])
            #expect(adviser.isSkipped(model1))
            #expect(!adviser.isSkipped(model2))
        }

        do {
            let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: 60_000_000_000)))
            let transport = RecordingTransport { host in
                host == "m1.test" ? serverErrorResponse() : okChatCompletionStreamResponse(content: "stream-fallback")
            }
            let session = GPTSession(client: transport, retryAdviser: adviser)

            let stream = try await session.stream(streamPrompt(), model: qualifiedModel)
            var collected = ""
            for try await event in stream {
                if case .completed(let done) = event {
                    collected = done.data.message?.text ?? ""
                }
            }
            #expect(collected == "stream-fallback")
            #expect(transport.hosts == ["m1.test", "m2.test"])
            #expect(adviser.isSkipped(model1))
            #expect(!adviser.isSkipped(model2))
        }

        do {
            let adviser = RetryAdviser(strategy: .init(backOff: .simple(delay: 60_000_000_000)))
            let transport = RecordingTransport { host in
                host == "m1.test" ? serverErrorResponse() : okChatCompletionResponse(id: "resp_cache_2")
            }
            let session = GPTSession(client: transport, retryAdviser: adviser)

            let ref = try await session.prepareCache(for: cachePrompt(), model: qualifiedModel)
            #expect(ref?.reference.id == "resp_cache_2")
            #expect(transport.hosts == ["m1.test", "m2.test"])
            #expect(adviser.isSkipped(model1))
            #expect(!adviser.isSkipped(model2))
        }
    }
}
