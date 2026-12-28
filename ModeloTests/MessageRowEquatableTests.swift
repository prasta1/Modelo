import XCTest
@testable import Modelo

/// Each transcript re-render rebuilds every row with fresh action closures. Rows compare
/// equal unless something they display changed, so finished messages are skipped (their
/// own content changes still redraw them, via the model's observation tracking).
@MainActor
final class MessageRowEquatableTests: XCTestCase {
    private let msg = Message(role: .assistant, content: "Long finished reply")

    func test_freshClosuresAloneDontCountAsAChange() {
        let a = MessageRow(message: msg, modelName: "m", onReuse: { _ in }, isLiveStreaming: false)
        let b = MessageRow(message: msg, modelName: "m", onReuse: { _ in }, isLiveStreaming: false)
        XCTAssertEqual(a, b)
    }

    func test_displayedStateChangesDoCount() {
        let base = MessageRow(message: msg, modelName: "m")
        XCTAssertNotEqual(base, MessageRow(message: msg, modelName: "m", isLiveStreaming: true))
        XCTAssertNotEqual(base, MessageRow(message: msg, modelName: "m", openArtifactID: "a"))
        XCTAssertNotEqual(base, MessageRow(message: msg, modelName: "other"))
        XCTAssertNotEqual(base, MessageRow(message: Message(role: .assistant, content: "Long finished reply"),
                                           modelName: "m"))
        XCTAssertNotEqual(base, MessageRow(message: msg, modelName: "m", live: LiveReply(message: msg)))
    }

    func test_liveReplyComparesByIdentity() {
        let live = LiveReply(message: msg)
        XCTAssertEqual(MessageRow(message: msg, live: live), MessageRow(message: msg, live: live))
        XCTAssertNotEqual(MessageRow(message: msg, live: live),
                          MessageRow(message: msg, live: LiveReply(message: msg)))
    }
}
