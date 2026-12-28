import Foundation

/// Splits a model's leading `<think>…</think>` block from its answer, for models that
/// write their reasoning into the reply text instead of a separate stream field (#55).
/// Used at display time, so replies saved before reasoning had its own field show the
/// same way.
enum ReasoningText {
    struct Parts: Equatable {
        /// The reasoning, trimmed; nil when there is none.
        let reasoning: String?
        /// What the model answered: the text after the reasoning block.
        let answer: String
        /// True while the block is still open (thinking, no answer yet).
        let isOpen: Bool
    }

    private static let open = "<think>"
    private static let close = "</think>"

    /// - `<think>reasoning</think>answer`, after any leading whitespace.
    /// - `<think>reasoning…` with no close yet: still thinking.
    /// - `reasoning</think>answer` with no opening tag: chat templates that put `<think>`
    ///   in the prompt (DeepSeek-R1 distills) leave it out of the reply.
    /// Anything else is all answer.
    static func split(_ text: String) -> Parts {
        let lead = text.drop { $0.isWhitespace }
        if lead.hasPrefix(open) {
            let body = lead.dropFirst(open.count)
            guard let end = body.range(of: close) else {
                return Parts(reasoning: trimmed(body), answer: "", isOpen: true)
            }
            return Parts(reasoning: trimmed(body[..<end.lowerBound]),
                         answer: String(body[end.upperBound...]).trimmingLeadingWhitespace(),
                         isOpen: false)
        }
        if let end = text.range(of: close), !text[..<end.lowerBound].contains(open) {
            return Parts(reasoning: trimmed(text[..<end.lowerBound]),
                         answer: String(text[end.upperBound...]).trimmingLeadingWhitespace(),
                         isOpen: false)
        }
        return Parts(reasoning: nil, answer: text, isOpen: false)
    }

    private static func trimmed(_ s: Substring) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

private extension String {
    func trimmingLeadingWhitespace() -> String {
        String(drop { $0.isWhitespace })
    }
}
