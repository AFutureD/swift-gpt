import Foundation
@testable import GPT
import HTTPTypes
import OpenAPIAsyncHTTPClient
import OpenAPIRuntime
#if canImport(os)
import os.log
#else
import Logging

private extension Logger {
    init() {
        self.init(label: "SessionTests")
    }
}
#endif
import SwiftDotenv
import Testing
import TestKit

private struct DelayedSuccessTransport: ClientTransport {
    let delayNanoseconds: UInt64

    func send(
        _ request: HTTPRequest,
        body _: HTTPBody?,
        baseURL: URL,
        operationID _: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(request.method == .post)
        #expect(baseURL.path == "/chat/completions")

        try await Task.sleep(nanoseconds: delayNanoseconds)

        let responseBody = """
        {
          "choices": [
            {
              "finish_reason": "stop",
              "index": 0,
              "logprobs": null,
              "message": {
                "annotations": null,
                "audio": null,
                "content": "pong",
                "refusal": null,
                "role": "assistant",
                "tool_calls": null
              }
            }
          ],
          "created": 0,
          "id": "resp_123",
          "model": "gpt-4o-mini",
          "object": "chat.completion.chunk",
          "service_tier": null,
          "system_fingerprint": null,
          "usage": null
        }
        """

        let response = HTTPResponse(
            status: .ok,
            headerFields: [
                .contentType: "application/json"
            ]
        )

        return (response, HTTPBody(Data(responseBody.utf8)))
    }
}

@Test("testExmaple")
func testExmaple() async throws {
    try Dotenv.make()

    let client = AsyncHTTPClientTransport()
    let session = GPTSession(client: client)

    let prompt = Prompt(
        instructions: """
        be an echo server.
        what I send to you, you send back.

        the exceptions:
        1. send "ping", back "pong"
        2. send "ding", back "dang"
        """,
        inputs: [
            .text(.init(role: .developer, content: "Trim Spaces.")),
            .text(.init(role: .assistant, content: "Ok")),
            .text(.init(role: .user, content: "Ping")),
        ]
    )
    let openai = LLMProviderConfiguration(type: .OpenAI, name: "OpenAI", apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue, apiURL: "https://api.openai.com/v1")
    let model = LLMModelReference(model: .init(name: "gpt-4o-mini"), provider: openai)
    let response = try await session.stream(prompt, model: model)

    let logger = Logger()
    for try await event in response {
        logger.info("\(String(describing: event))")
    }
}

@Test("testExmaple2")
func testExmaple2() async throws {
    try Dotenv.make()

    let client = AsyncHTTPClientTransport()
    let session = GPTSession(client: client)

    let prompt = Prompt(
        instructions: """
        be an echo server.
        what I send to you, you send back.

        the exceptions:
        1. send "ping", back "pong"
        2. send "ding", back "dang"
        """,
        inputs: [
            .text(.init(role: .user, content: "Ping")),
        ]
    )
    let openai = LLMProviderConfiguration(type: .OpenAICompatible, name: "OpenAI", apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue, apiURL: "https://api.openai.com/v1")
    let model = LLMModelReference(model: .init(name: "gpt-4o"), provider: openai)
    let response = try await session.stream(prompt, model: model)

    let logger = Logger()
    for try await event in response {
        logger.info("\(String(describing: event))")
    }
}

@Test("testExmaple3")
func testExmaple3() async throws {
    try Dotenv.make()

    let client = AsyncHTTPClientTransport(configuration: .init(timeout: .milliseconds(5000)))
    let session = GPTSession(client: client, retryAdviser: .init(strategy: .init(backOff: .simple(delay: 10_000_000_000))))

    let prompt = Prompt(
        instructions: """
        be an echo server.
        what I send to you, you send back.

        the exceptions:
        1. send "ping", back "pong"
        2. send "ding", back "dang"
        """,
        inputs: [
            .text(.init(role: .user, content: "Ping")),
        ]
    )

    let openai1 = LLMProviderConfiguration(type: .OpenAICompatible, name: "OpenAI", apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue, apiURL: "https://api.openai.com/v1")
    let openai2 = LLMProviderConfiguration(type: .OpenAI, name: "OpenAI", apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue, apiURL: "https://api.openai.com")
    let gpt_4o_1 = LLMModelReference(model: .init(name: "gpt-4o"), provider: openai1)
    let gpt_4o_2 = LLMModelReference(model: .init(name: "gpt-4o"), provider: openai2)
    let response = try await session.stream(prompt, model: .init(name: "gpt-4o", models: [gpt_4o_2, gpt_4o_1]))

    let logger = Logger()
    for try await event in response {
        logger.info("\(String(describing: event))")
    }

    let response2 = try await session.stream(prompt, model: .init(name: "gpt-4o", models: [gpt_4o_2, gpt_4o_1]))
    for try await event in response2 {
        logger.info("\(String(describing: event))")
    }
}

@Test("testExmaple4")
func testExmaple4() async throws {
    try Dotenv.make()

    let client = AsyncHTTPClientTransport()
    let session = GPTSession(client: client)

    let prompt = Prompt(
        instructions: """
        be an echo server.
        what I send to you, you send back.

        the exceptions:
        1. send "ping", back "pong"
        2. send "ding", back "dang"
        """,
        inputs: [
            .text(.init(role: .user, content: "Ping")),
        ],
        stream: false
    )
    let openai = LLMProviderConfiguration(
        type: .OpenAICompatible,
        name: "OpenAI",
        apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue,
        apiURL: "https://api.openai.com/v1"
    )
    let model = LLMModelReference(model: .init(name: "gpt-4o"), provider: openai)
    let response = try await session.generate(prompt, model: model)

    let logger = Logger()
    logger.info("\(String(describing: response))")
}

@Test("testGenerateTimeout")
func testGenerateTimeout() async throws {
    let session = GPTSession(client: DelayedSuccessTransport(delayNanoseconds: 300_000_000))
    let prompt = Prompt(
        inputs: [
            .text("ping")
        ],
        stream: false
    )
    let model = LLMModelReference(
        model: .init(name: "gpt-4o-mini"),
        provider: .init(
            type: .OpenAICompatible,
            name: "Mock",
            apiKey: "test-key",
            apiURL: "https://example.com"
        )
    )

    do {
        _ = try await session.generate(prompt, model: model, timeout: 0.05)
        Issue.record("Expected generate to time out")
    } catch {
        #expect("\(type(of: error))" == "TimedOutError")
    }

    #expect(session.conversation == nil)
}

@Test("testConversationBlock")
func testConversationBlock() async throws {
    try Dotenv.make()
    let client = AsyncHTTPClientTransport()
    let openai = LLMProviderConfiguration(type: .OpenAICompatible, name: "OpenAI", apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue, apiURL: "https://api.openai.com/v1")
    let model = LLMModelReference(model: .init(name: "gpt-4o"), provider: openai)

    let session = GPTSession(client: client, conversation: nil)

    do {
        let prompt = Prompt(
            inputs: [
                .text("Hi, I'm John."),
            ],
            stream: false
        )

        let _: ModelResponse = try await session.generate(prompt, model: model)
        #expect(session.conversation != nil)
        #expect(session.conversation?.items.count == 2)
    }

    do {
        let prompt = Prompt(
            inputs: [
                .text("What's my name?"),
            ],
            stream: false
        )

        let response: ModelResponse = try await session.generate(prompt, model: model)
        #expect(session.conversation != nil)
        #expect(session.conversation?.items.count == 4)
        #expect(response.message?.text?.contains("John") == true)
        print("response: \(String(describing: response))")
    }
}

@Test("testConversationStream")
func testConversationStream() async throws {
    try Dotenv.make()
    let client = AsyncHTTPClientTransport()
    let openai = LLMProviderConfiguration(
        type: .OpenAICompatible,
        name: "OpenAI",
        apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue,
        apiURL: "https://api.openai.com/v1"
    )
    let gpt4o = LLMModelReference(model: .init(name: "gpt-4o"), provider: openai)

    let session = GPTSession(client: client, conversation: nil)

    do {
        let prompt = Prompt(
            inputs: [
                .text("Hi, I'm John."),
            ]
        )

        let stream = try await session.stream(prompt, model: gpt4o)
        for try await event in stream {
            print("event: \(String(describing: event))")
        }
        #expect(session.conversation != nil)
        #expect(session.conversation?.items.count == 2)
    }

    do {
        let prompt = Prompt(
            inputs: [
                .text("What's my name?"),
            ]
        )

        let stream = try await session.stream(prompt, model: gpt4o)
        // #expect(response.message?.text?.contains("John") == true)
        for try await event in stream {
            print("event: \(String(describing: event))")
        }

        #expect(session.conversation != nil)
        #expect(session.conversation?.items.count == 4)
    }
}

@Test("testConversationSerialization")
func testConversationSerialization() async throws {
    try Dotenv.make()
    let client = AsyncHTTPClientTransport()
    let openai = LLMProviderConfiguration(type: .OpenAICompatible, name: "OpenAI", apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue, apiURL: "https://api.openai.com/v1")
    let model = LLMModelReference(model: .init(name: "gpt-4o"), provider: openai)

    let data: Data
    do {
        let prompt = Prompt(
            inputs: [
                .text("Hi, I'm John."),
            ],
            stream: false
        )

        let session = GPTSession(client: client, conversation: nil)
        let _: ModelResponse = try await session.generate(prompt, model: model)
        #expect(session.conversation != nil)
        #expect(session.conversation?.items.count == 2)

        data = try JSONEncoder().encode(session.conversation)
    }

    do {
        let prompt = Prompt(
            inputs: [
                .text("What's my name?"),
            ],
            stream: false
        )

        let conversation = try! JSONDecoder().decode(Conversation.self, from: data)
        let session = GPTSession(client: client, conversation: conversation)
        let response: ModelResponse = try await session.generate(prompt, model: model)
        #expect(session.conversation != nil)
        #expect(session.conversation?.items.count == 4)
        #expect(response.message?.text?.contains("John") == true)

        print("response: \(String(describing: response))")
    }
}

@Test("textConversationMaxItems")
func textConversationMaxItems() async throws {
    try Dotenv.make()
    let client = AsyncHTTPClientTransport()
    let openai = LLMProviderConfiguration(type: .OpenAICompatible, name: "OpenAI", apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue, apiURL: "https://api.openai.com/v1")
    let model = LLMModelReference(model: .init(name: "gpt-4o"), provider: openai)

    var conversation = Conversation()
    conversation.items = [
        .input(.text("Hi, I am John.")),
        .input(.text("I am 18 years old.")),
        .input(.text("I like Progammming.")),
    ]

    let session = GPTSession(client: client, conversation: conversation)

    do {
        let prompt = Prompt(
            inputs: [
                .text("How old am I."),
            ],
            stream: false,
            context: .init(maxItemCount: 3)
        )

        let response: ModelResponse = try await session.generate(prompt, model: model)
        #expect(response.message?.text?.contains("18") ?? false)
    }

    do {
        let prompt = Prompt(
            inputs: [
                .text("What is my name?"),
            ],
            stream: false,
            context: .init(maxItemCount: 3)
        )

        let response: ModelResponse = try await session.generate(prompt, model: model)
        #expect(!(response.message?.text?.contains("John") ?? true))
    }
}

@Test("testExtraBody")
func testExtraBody() async throws {
    try Dotenv.make()

    let client = AsyncHTTPClientTransport()
    let session = GPTSession(client: client, logger: .init(label: "Test"))

    let prompt = Prompt(
        inputs: [
            .text(.init(role: .user, content: "我看到这个视频后没有笑")),
        ],
        extraBody: ["translation_options": ["source_lang": "auto", "target_lang": "English"]]
    )
    let configuration = LLMProviderConfiguration(type: .OpenAICompatible, name: "QWen", apiKey: Dotenv["DASHSCOPE_API_KEY"]!.stringValue, apiURL: "https://dashscope.aliyuncs.com/compatible-mode/v1")
    let model = LLMModelReference(model: .init(name: "qwen-mt-turbo"), provider: configuration)
    let response = try await session.stream(prompt, model: model)

    let logger = Logger()
    for try await event in response {
        logger.info("\(String(describing: event))")
    }
}

@Test("testImageInputWithURL")
func testImageInputWithURL() async throws {
    try Dotenv.make()

    let client = AsyncHTTPClientTransport()
    let session = GPTSession(client: client, logger: .init(label: "Test"))

    let prompt = Prompt(
        inputs: [
            .image(.init(role: .user, externalID: nil, url: "https://upload.wikimedia.org/wikipedia/commons/thumb/d/dd/Gfp-wisconsin-madison-the-nature-boardwalk.jpg/2560px-Gfp-wisconsin-madison-the-nature-boardwalk.jpg", base64: nil, detail: nil)),
            .text(.init(role: .user, content: "What is in this image?")),
        ]
    )
    let configuration = LLMProviderConfiguration(type: .OpenAICompatible, name: "OpenAI", apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue, apiURL: "https://api.openai.com/v1")
    let model = LLMModelReference(model: .init(name: "gpt-5-mini"), provider: configuration)
    let response = try await session.stream(prompt, model: model)

    let logger = Logger()
    for try await event in response {
        if case .completed(let response) = event {
            logger.info("\(response.data.message?.text ?? "nil")")
        }
    }
}

@Test("testImageInputWithFile")
func testImageInputWithFile() async throws {
    try Dotenv.make()

    let client = AsyncHTTPClientTransport()
    let session = GPTSession(client: client, logger: .init(label: "Test"))

    guard let url = Bundle.module.url(forResource: "Gfp-wisconsin-madison-the-nature-boardwalk", withExtension: "jpg") else {
        Issue.record("image not found")
        return
    }

    let data = try Data(contentsOf: url)

    let prompt = Prompt(
        inputs: [
            .image(.init(role: .user, externalID: nil, url: nil, base64: "data:image/jpeg;base64,\(data.base64EncodedString())", detail: nil)),
            .text(.init(role: .user, content: "What is in this image?")),
        ]
    )
    let configuration = LLMProviderConfiguration(type: .OpenAICompatible, name: "OpenAI", apiKey: Dotenv["OPENAI_API_KEY"]!.stringValue, apiURL: "https://api.openai.com/v1")
    let model = LLMModelReference(model: .init(name: "gpt-5-mini"), provider: configuration)
    let response = try await session.stream(prompt, model: model)

    let logger = Logger()
    for try await event in response {
        if case .completed(let response) = event {
            logger.info("\(response.data.message?.text ?? "nil")")
        }
    }
}

@Test("testExmapleGeminiBlock")
func testExmapleGeminiBlock() async throws {
    try Dotenv.make()

    let client = AsyncHTTPClientTransport()
    let session = GPTSession(client: client)

    let prompt = Prompt(
        instructions: """
        be an echo server.
        what I send to you, you send back.

        the exceptions:
        1. send "ping", back "pong"
        2. send "ding", back "dang"
        """,
        inputs: [
            .text(.init(role: .developer, content: "Trim Spaces.")),
            .text(.init(role: .assistant, content: "Ok")),
            .text(.init(role: .user, content: "  Ping  ")),
        ],
        stream: true
    )
    let openai = LLMProviderConfiguration(type: .Gemini, name: "OpenAI", apiKey: Dotenv["GEMINI_API_KEY"]!.stringValue, apiURL: "https://generativelanguage.googleapis.com/v1beta")
    let model = LLMModelReference(model: .init(name: "gemini-2.0-flash"), provider: openai)
//    let response = try await session.generate(prompt, model: model)
    
    let response = try await session.stream(prompt, model: model)
    
    let logger = Logger()
    for try await event in response {
        logger.info("\(String(describing: event))")
    }
}
