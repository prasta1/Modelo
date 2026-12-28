import XCTest
import SwiftData
@testable import Modelo

/// #55: model reasoning kept apart from the answer and shown collapsed.
@MainActor
final class ReasoningTests: XCTestCase {
    // MARK: ReasoningText.split

    func test_split_plainReply_isAllAnswer() {
        XCTAssertEqual(ReasoningText.split("Hello there"),
                       .init(reasoning: nil, answer: "Hello there", isOpen: false))
    }

    func test_split_closedThinkBlock() {
        XCTAssertEqual(ReasoningText.split("  <think>\nweigh options\n</think>\n\nThe answer"),
                       .init(reasoning: "weigh options", answer: "The answer", isOpen: false))
    }

    func test_split_openThinkBlock_isStillThinking() {
        XCTAssertEqual(ReasoningText.split("<think>first, "),
                       .init(reasoning: "first,", answer: "", isOpen: true))
        XCTAssertEqual(ReasoningText.split("<think>"),
                       .init(reasoning: nil, answer: "", isOpen: true))
    }

    /// Templates that put `<think>` in the prompt leave only the closing tag in the reply.
    func test_split_closingTagOnly() {
        XCTAssertEqual(ReasoningText.split("mull it over</think>Done."),
                       .init(reasoning: "mull it over", answer: "Done.", isOpen: false))
    }

    func test_split_tagsLaterInTheAnswer_areLeftAlone() {
        let text = "Use <think>tags</think> like this."
        XCTAssertEqual(ReasoningText.split(text), .init(reasoning: nil, answer: text, isOpen: false))
    }

    // MARK: LiveReply

    func test_liveReply_appendsReasoning() {
        let live = LiveReply(message: Message(role: .assistant, content: ""))
        live.appendReasoning("a")
        live.appendReasoning("")
        live.appendReasoning("b")
        XCTAssertEqual(live.reasoning, "ab")
        XCTAssertEqual(live.revision, 2)
    }

    // MARK: ChatSession

    private func run(_ events: [StreamEvent]) async throws -> (Conversation, ChatSession, ModelContext) {
        let schema = Schema([Server.self, Conversation.self, Message.self, UsageRecord.self])
        let context = ModelContext(try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let session = ChatSession(client: FakeProvider(events: events), context: context,
                                  recorder: UsageRecorder(context: context))
        let server = Server(label: "Studio", host: "studio"); context.insert(server)
        let convo = Conversation(modelID: "m", serverID: server.id); context.insert(convo)
        await session.send("Why?", in: convo, server: server)
        return (convo, session, context)
    }

    func test_streamedReasoning_isSavedApartFromTheAnswer() async throws {
        let (convo, session, _) = try await run([
            .reasoning("Let me "), .reasoning("think."), .delta("Because."),
            .usage(promptTokens: 5, completionTokens: 4)])
        let reply = try XCTUnwrap(convo.messages.first { $0.role == .assistant })
        XCTAssertEqual(reply.content, "Because.")
        XCTAssertEqual(reply.reasoning, "Let me think.")
        XCTAssertNil(session.errorText)
    }

    func test_noReasoning_leavesTheFieldNil() async throws {
        let (convo, _, _) = try await run([.delta("Hi"), .usage(promptTokens: 1, completionTokens: 1)])
        XCTAssertNil(convo.messages.first { $0.role == .assistant }?.reasoning)
    }

    /// Reasoning but no answer: the reasoning stays, and the turn says it ended.
    func test_reasoningOnly_keepsTheReasoning_andFlagsNoAnswer() async throws {
        let (convo, session, _) = try await run([.reasoning("Thinking forever"),
                                                  .usage(promptTokens: 5, completionTokens: 9)])
        let reply = try XCTUnwrap(convo.messages.first { $0.role == .assistant })
        XCTAssertEqual(reply.reasoning, "Thinking forever")
        XCTAssertTrue(session.errorText?.contains("ended its turn without replying") == true)
    }

    /// Same for a model that writes its thinking into the reply text.
    func test_thinkTagsOnly_countAsNoAnswer() async throws {
        let (_, session, _) = try await run([.delta("<think>hmm</think>"),
                                              .usage(promptTokens: 5, completionTokens: 3)])
        XCTAssertTrue(session.errorText?.contains("ended its turn without replying") == true)
    }

    /// The decode clock starts at the first reasoning token: the server's completion
    /// count includes reasoning, so starting at the answer overstated tok/s.
    func test_ttft_isTheFirstReasoningToken() async throws {
        let provider = FakeProvider(events: [.reasoning("a"), .reasoning("b"), .delta("c"),
                                             .usage(promptTokens: 1, completionTokens: 3)],
                                    deltaDelay: 0.3)   // delays only the answer's delta
        let schema = Schema([Server.self, Conversation.self, Message.self, UsageRecord.self])
        let context = ModelContext(try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let session = ChatSession(client: provider, context: context, recorder: UsageRecorder(context: context))
        let server = Server(label: "Studio", host: "studio"); context.insert(server)
        let convo = Conversation(modelID: "m", serverID: server.id); context.insert(convo)
        await session.send("Hi", in: convo, server: server)
        let usage = try XCTUnwrap(try context.fetch(FetchDescriptor<UsageRecord>()).first)
        // Reasoning arrives at once; the answer 300ms later. Timed to the answer, TTFT would be ≥300.
        XCTAssertLessThan(usage.ttftMillis, 200, "TTFT is measured to the first reasoning token")
    }
}
