import Foundation
import Observation

/// The text of the assistant reply that is streaming right now, held outside SwiftData.
///
/// Invariant: `Message.content` doesn't change while a round streams. `ChatSession` appends
/// each ~20fps flush here and writes the text into the message once, when the round ends
/// (finished, stopped or failed). Writing every flush into the model dirtied its
/// `Conversation`, and each `@Query<Conversation>` (window and sidebar) re-fetched and
/// re-sorted every conversation 20×/s (#81). Only the streaming row observes `text`.
///
/// One exception: when an `</artifact>` closes mid-reply the session commits right away, so
/// the artifact panel (which reads saved messages) can auto-open it while the reply goes on.
@Observable
@MainActor
final class LiveReply {
    /// The assistant message this text belongs to.
    let message: Message
    private(set) var text: String
    /// Reasoning streamed apart from the reply (#55); saved to `Message.reasoning` with the text.
    private(set) var reasoning: String
    /// Bumped on every append; a cheap value for views to follow growth by (#20) without
    /// reading `text` itself.
    private(set) var revision = 0

    private static let artifactClose = "</artifact>"

    init(message: Message) {
        self.message = message
        self.text = message.content
        self.reasoning = message.reasoning ?? ""
    }

    /// Appends a piece of streamed reasoning.
    func appendReasoning(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        reasoning += chunk
        revision += 1
    }

    /// Appends a chunk. Returns true when it completed an `</artifact>` tag, including
    /// one split across chunks, so the caller can commit the finished artifact.
    @discardableResult
    func append(_ chunk: String) -> Bool {
        guard !chunk.isEmpty else { return false }
        text += chunk
        revision += 1
        // Search only the new chunk plus enough earlier characters to catch a tag that
        // started in the previous chunk, so this stays cheap on a long reply.
        let window = chunk.count + Self.artifactClose.count - 1
        let tail = text.suffix(window)
        return tail.range(of: Self.artifactClose, options: .caseInsensitive) != nil
    }
}
