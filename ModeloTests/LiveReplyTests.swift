import XCTest
import SwiftData
@testable import Modelo

/// A provider whose single stream the test feeds event by event, so it can look at the
/// session mid-reply.
private final class ControlledProvider: ChatProvider {
    private(set) var continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation?

    func fetchModels(endpoint: Endpoint) async throws -> [LMStudioModel] { [] }
    func streamChat(endpoint: Endpoint, modelID: String, messages: [Message],
                    systemPrompt: String, sampling: SamplingParams,
                    tools: [ToolSpec]?) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { self.continuation = $0 }
    }
}

@MainActor
final class LiveReplyTests: XCTestCase {
    // MARK: LiveReply

    func test_append_growsTextAndRevision() {
        let live = LiveReply(message: Message(role: .assistant, content: ""))
        live.append("Hel")
        live.append("lo")
        live.append("")
        XCTAssertEqual(live.text, "Hello")
        XCTAssertEqual(live.revision, 2, "an empty chunk isn't a change")
    }

    func test_append_reportsAClosedArtifact_evenSplitAcrossChunks() {
        let live = LiveReply(message: Message(role: .assistant, content: ""))
        XCTAssertFalse(live.append("<artifact title=\"T\" type=\"code\">x</arti"))
        XCTAssertTrue(live.append("fact> and more"))
        XCTAssertFalse(live.append(" text after it"), "an earlier tag doesn't count again")
        XCTAssertTrue(live.append("<artifact>y</ARTIFACT>"), "the tag is case-insensitive")
    }

    // MARK: ChatSession

    private func makeContext() throws -> ModelContext {
        let schema = Schema([Server.self, Conversation.self, Message.self, UsageRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [config]))
    }

    private func until(_ condition: () -> Bool, _ what: String) async throws {
        for _ in 0..<2000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("timed out waiting for: \(what)")
    }

    private struct Setup {
        let session: ChatSession
        let provider: ControlledProvider
        let convo: Conversation
        let server: Server
    }

    private func makeSetup() throws -> Setup {
        let context = try makeContext()
        let provider = ControlledProvider()
        let session = ChatSession(client: provider, context: context,
                                  recorder: UsageRecorder(context: context))
        let server = Server(label: "Studio", host: "studio"); context.insert(server)
        let convo = Conversation(modelID: "m", serverID: server.id); context.insert(convo)
        return Setup(session: session, provider: provider, convo: convo, server: server)
    }

    /// #81: streamed text stays out of SwiftData until the round ends, so the
    /// conversation queries don't re-fetch on every flush.
    func test_streamedText_reachesTheMessageOnlyWhenTheRoundEnds() async throws {
        let s = try makeSetup()
        let turn = Task { await s.session.send("Hi", in: s.convo, server: s.server) }
        try await until({ s.provider.continuation != nil }, "stream opened")

        s.provider.continuation?.yield(.delta("Hello"))   // first token flushes at once
        try await until({ s.session.liveReply?.text == "Hello" }, "live text")
        let assistant = try XCTUnwrap(s.session.liveReply?.message)
        XCTAssertEqual(assistant.content, "", "nothing is written into the message mid-stream")

        s.provider.continuation?.yield(.delta(" world"))
        s.provider.continuation?.yield(.usage(promptTokens: 3, completionTokens: 2))
        s.provider.continuation?.finish()
        await turn.value

        XCTAssertEqual(assistant.content, "Hello world")
        XCTAssertNil(s.session.liveReply)
    }

    func test_aClosedArtifact_isSavedMidStream() async throws {
        let s = try makeSetup()
        let turn = Task { await s.session.send("Make a page", in: s.convo, server: s.server) }
        try await until({ s.provider.continuation != nil }, "stream opened")

        let artifact = "<artifact title=\"T\" type=\"html\" identifier=\"p\"><p>hi</p></artifact>"
        s.provider.continuation?.yield(.delta(artifact))
        try await until({ s.session.liveReply?.message.content == artifact },
                        "artifact saved for the panel")

        s.provider.continuation?.finish()
        await turn.value
    }

    func test_stoppingMidStream_keepsTheStreamedText() async throws {
        let s = try makeSetup()
        let turn = Task { await s.session.send("Hi", in: s.convo, server: s.server) }
        try await until({ s.provider.continuation != nil }, "stream opened")

        s.provider.continuation?.yield(.delta("Partial"))
        try await until({ s.session.liveReply?.text == "Partial" }, "live text")
        let assistant = try XCTUnwrap(s.session.liveReply?.message)

        turn.cancel()
        await turn.value

        XCTAssertEqual(assistant.content, "Partial")
        XCTAssertNil(s.session.liveReply)
        XCTAssertFalse(s.session.isStreaming)
    }

    func test_aStreamError_keepsTheStreamedText() async throws {
        struct Boom: Error {}
        let s = try makeSetup()
        let turn = Task { await s.session.send("Hi", in: s.convo, server: s.server) }
        try await until({ s.provider.continuation != nil }, "stream opened")

        s.provider.continuation?.yield(.delta("Half a"))
        try await until({ s.session.liveReply?.text == "Half a" }, "live text")
        let assistant = try XCTUnwrap(s.session.liveReply?.message)

        s.provider.continuation?.finish(throwing: Boom())
        await turn.value

        XCTAssertEqual(assistant.content, "Half a")
        XCTAssertTrue(s.session.lastTurnFailed)
        XCTAssertNil(s.session.liveReply)
    }
}
