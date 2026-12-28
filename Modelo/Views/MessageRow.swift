import SwiftUI
import AppKit

/// One chat turn, Native Refined (handoff §5.2). Your turns are right-aligned
/// bubbles (tight top-right corner). The model's turns are full-width: a
/// `ModeloMark` + model-name header, body text, any tool-call cards, and a
/// metrics footer (tok/s · tokens) with copy / share actions.
struct MessageRow: View {
    let message: Message
    /// Model label shown in the assistant header (the conversation's model id).
    var modelName: String = ""
    /// Invoked with the message when "edit & resend" is tapped on the user's own
    /// turn; ChatView drops it into the composer and forks a branch. Nil hides it.
    var onReuse: ((Message) -> Void)? = nil
    /// Invoked with the leaf of a sibling branch when the ◀ k/n ▶ control is used,
    /// so ChatView can re-select the active path. Nil hides the control.
    var onSelectBranch: ((Message) -> Void)? = nil
    /// Invoked to re-run an assistant turn as a new sibling branch (§1.3). Nil hides
    /// the regenerate action.
    var onRegenerate: ((Message) -> Void)? = nil
    /// True only for the assistant turn that is actively streaming. While set, the
    /// body renders as plain `Text` (re-parsing Markdown on every delta is wasteful);
    /// it swaps to `MarkdownText` once the turn completes.
    var isLiveStreaming: Bool = false
    /// Opens the tapped artifact (by id) in the side panel; nil disables artifact cards.
    var onOpenArtifact: ((String) -> Void)? = nil
    /// The artifact currently shown in the panel, so its card reads as active.
    var openArtifactID: String? = nil
    /// The reply streaming into this message, if any. Its text isn't saved into the
    /// message until the round ends (#81), so the row shows it from here meanwhile.
    var live: LiveReply? = nil
    // Shared with the composer and the View menu; default kept in sync across sites.
    @AppStorage("messageFontSize") private var messageFontSize: Double = 15
    @State private var copied = false
    @State private var saved = false

    /// The reply as streamed or saved: the live text while this message streams.
    private var rawText: String { live?.text ?? message.content }
    /// The reply with any leading `<think>` block split off (#55). Assistant only.
    private var replyParts: ReasoningText.Parts {
        message.role == .assistant
            ? ReasoningText.split(rawText)
            : ReasoningText.Parts(reasoning: nil, answer: rawText, isOpen: false)
    }
    /// What the row shows, copies and shares: the answer, without the reasoning.
    private var shownText: String { replyParts.answer }
    /// The reasoning to show above the answer: streamed apart from the reply (live or
    /// saved), else a `<think>` block written into it.
    private var reasoningText: String? {
        let streamed = live?.reasoning ?? message.reasoning ?? ""
        return streamed.isEmpty ? replyParts.reasoning : streamed
    }

    private var isUser: Bool { message.role == .user }

    var body: some View {
        // Single-root wrapper keeps this row "unary": its top-level shape is one
        // VStack regardless of role, so the LazyVStack can template row identity
        // from msg.id without evaluating every row's body on each list diff.
        VStack(alignment: .leading, spacing: 0) {
            if message.role == .tool {
                ToolCard(title: "🔧 \(message.toolName ?? "tool")", detail: message.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if isUser {
                userTurn
            } else {
                assistantTurn
            }
        }
    }

    // MARK: User — right-aligned bubble

    private var userTurn: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                userBubble
                hoverBar
            }
        }
    }

    private var userBubble: some View {
        let imageAtts = message.attachmentsJSON.flatMap { MessageAttachment.decodeList($0) } ?? []
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            if !imageAtts.isEmpty { attachmentThumbs(imageAtts) }
            // Skill turns show which skill ran; its instructions stay out of the bubble (§3.7).
            if let skill = message.skillName {
                Label(skill, systemImage: "sparkles")
                    .font(Theme.metric(10))
                    .foregroundStyle(Theme.amber)
                    .padding(.horizontal, Theme.Space.s)
                    .padding(.vertical, 3)
                    .background(Theme.amber.opacity(0.12), in: Capsule())
            }
            if !message.content.isEmpty || message.skillName == nil {
                Text(message.content)
                    .font(.system(size: messageFontSize))
                    .lineSpacing(messageFontSize * 0.22)
                    .foregroundStyle(Theme.textHi)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.vertical, Theme.Space.m)
        .frame(maxWidth: 520, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.fill, in: userBubbleShape)
        .overlay(userBubbleShape.stroke(Theme.line))
    }

    /// A subtle speech-tail: the corner nearest the speaker (top-right) is tightened.
    private var userBubbleShape: some Shape {
        UnevenRoundedRectangle(
            topLeadingRadius: Theme.Radius.bubble,
            bottomLeadingRadius: Theme.Radius.bubble,
            bottomTrailingRadius: Theme.Radius.bubble,
            topTrailingRadius: Theme.Radius.bubbleTight,
            style: .continuous
        )
    }

    // MARK: Assistant — full-width turn

    private var assistantTurn: some View {
        let calls = message.toolCallsJSON.flatMap { ToolCall.decodeList($0) } ?? []
        let imageAtts = message.attachmentsJSON.flatMap { MessageAttachment.decodeList($0) } ?? []
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Space.s) {
                ModeloMark(size: 13)
                Text(modelName.isEmpty ? "Assistant" : modelName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.textHi)
                    .lineLimit(1)
                Text(Theme.timeFormatter.string(from: message.createdAt))
                    .font(.mono(11))
                    .foregroundStyle(Theme.textDim)
            }
            .padding(.bottom, Theme.Space.m)

            if !imageAtts.isEmpty {
                attachmentThumbs(imageAtts).padding(.bottom, Theme.Space.snug)
            }

            let reasoning = reasoningText
            if let reasoning {
                ReasoningBlock(text: reasoning,
                               isThinking: isLiveStreaming && shownText.isEmpty && calls.isEmpty)
                    .padding(.bottom, Theme.Space.m)
            }

            // Empty assistant content (pre-first-token) shows the blinking caret.
            if shownText.isEmpty && calls.isEmpty && reasoning == nil {
                BlinkingCursor()
            } else if !shownText.isEmpty {
                if isLiveStreaming {
                    streamingBody
                } else {
                    renderedContent
                }
            }

            if !calls.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.tight) {
                    ForEach(Array(calls.enumerated()), id: \.offset) { _, call in
                        ToolCard(title: "🔧 \(call.name)(…)", detail: call.arguments, language: "json")
                    }
                }
                .padding(.top, shownText.isEmpty ? 0 : 12)
            }

            if !shownText.isEmpty {
                metricsRow.padding(.top, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Body while tokens are still arriving: plain text (cheap per delta), with an
    /// artifact being written shown as a collapsible draft box instead of raw markup.
    @ViewBuilder private var streamingBody: some View {
        let segments: [StreamingSegment] = onOpenArtifact == nil
            ? [.text(shownText)]
            : ArtifactParser.streamingSegments(from: shownText)
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let text):
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(StreamingMarkdown.attributed(text))
                            .font(.system(size: messageFontSize))
                            .lineSpacing(messageFontSize * 0.3)
                            .foregroundStyle(Theme.textMid)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .artifact(let art):
                    ArtifactCard(artifact: art, isOpen: openArtifactID == art.id) {
                        onOpenArtifact?(art.id)
                    }
                case .draft(let title, let kind, let code):
                    ArtifactDraftBox(title: title, kind: kind, code: code)
                }
            }
        }
    }

    /// Completed assistant body: Markdown with any `<artifact>` blocks replaced by
    /// compact, tappable cards interleaved at their original position (§2.4).
    @ViewBuilder private var renderedContent: some View {
        let segments: [ArtifactSegment] = onOpenArtifact == nil
            ? [.text(shownText)]
            : ArtifactParser.segments(from: shownText)
        if segments.count == 1, case .text = segments[0] {
            MarkdownText(content: shownText, fontSize: messageFontSize)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: Theme.Space.snug) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    switch seg {
                    case .text(let t):
                        if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            MarkdownText(content: t, fontSize: messageFontSize)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    case .artifact(let art):
                        ArtifactCard(artifact: art, isOpen: openArtifactID == art.id) {
                            onOpenArtifact?(art.id)
                        }
                    }
                }
            }
        }
    }

    private func attachmentThumbs(_ atts: [MessageAttachment]) -> some View {
        HStack(spacing: Theme.Space.xs) {
            ForEach(atts) { att in
                if let img = NSImage(data: att.data) {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 120, height: 90)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    // MARK: Assistant metrics footer (always shown once the turn has content)

    private var metricsRow: some View {
        HStack(spacing: Theme.Space.l) {
            if let tps = message.tokensPerSecond {
                Text(String(format: "%.0f tok/s", tps))
                    .help("Decode speed: tokens ÷ time from the first token to the end")
            }
            if let e2e = message.endToEndTokensPerSecond {
                Text(String(format: "%.0f e2e", e2e))
                    .help("End-to-end speed: tokens ÷ the whole request, including prompt processing and time to first token")
            }
            if let tokens = message.tokenCount {
                Text("\(tokens) tok")
            }
            branchNav
            Spacer(minLength: 0)
            HStack(spacing: 1) {
                // Regenerate is hidden on the actively-streaming turn (nothing to re-run yet).
                if let onRegenerate, !isLiveStreaming {
                    iconButton("arrow.clockwise", help: "Regenerate this response on a new branch") {
                        onRegenerate(message)
                    }
                }
                iconButton(copied ? "checkmark" : "doc.on.doc",
                           help: "Copy response",
                           tint: copied ? Theme.green : Theme.textMute,
                           action: copy)
                iconButton(saved ? "checkmark" : "arrow.down.doc",
                           help: "Save to Downloads as Markdown",
                           tint: saved ? Theme.green : Theme.textMute,
                           action: saveToDownloads)
                ShareLink(item: shownText) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textMute)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Share")
            }
            .padding(.horizontal, Theme.Space.xs)
            .padding(.vertical, 3)
            .background(Theme.fillHi, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.5))
        }
        .font(.mono(10))
        .monospacedDigit()
        .foregroundStyle(Theme.textDim)
    }

    // MARK: Branch navigation — ◀ k/n ▶ across sibling turns (§1.2)

    /// Sibling switcher, shown only when this turn has more than one branch. Tapping
    /// an arrow re-selects the conversation's active leaf onto the chosen sibling.
    @ViewBuilder private var branchNav: some View {
        let sibs = message.siblings
        if sibs.count > 1, let onSelectBranch {
            let idx = message.siblingIndex
            HStack(spacing: 3) {
                branchArrow("chevron.left", enabled: idx > 0) {
                    onSelectBranch(sibs[idx - 1].subtreeLeaf)
                }
                Text("\(idx + 1)/\(sibs.count)")
                    .font(.mono(9))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textDim)
                branchArrow("chevron.right", enabled: idx < sibs.count - 1) {
                    onSelectBranch(sibs[idx + 1].subtreeLeaf)
                }
            }
        }
    }

    private func branchArrow(_ symbol: String, enabled: Bool,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(enabled ? Theme.textMute : Theme.textFaint.opacity(0.4))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(symbol == "chevron.left" ? "Previous response" : "Next response")
    }

    // MARK: User hover row — actions + telemetry

    private var hoverBar: some View {
        HStack(spacing: Theme.Space.s) {
            Text(metaLine)
                .font(.mono(9))
                .monospacedDigit()
                .foregroundStyle(Theme.textDim)
            branchNav
            if !shownText.isEmpty { actionCluster }
        }
        .padding(.horizontal, Theme.Space.hair)
    }

    /// "142 tok/s · 88 e2e · 13:05" — shown on hover only.
    private var metaLine: String {
        var parts: [String] = []
        if let tps = message.tokensPerSecond { parts.append(String(format: "%.0f tok/s", tps)) }
        if let e2e = message.endToEndTokensPerSecond { parts.append(String(format: "%.0f e2e", e2e)) }
        parts.append(Theme.timeFormatter.string(from: message.createdAt))
        return parts.joined(separator: " · ")
    }

    private var actionCluster: some View {
        HStack(spacing: 1) {
            iconButton(copied ? "checkmark" : "doc.on.doc",
                       help: "Copy",
                       tint: copied ? Theme.green : Theme.textMute,
                       action: copy)
            shareButton
            if let onReuse {
                iconButton("arrow.uturn.up", help: "Edit & resend") { onReuse(message) }
            }
        }
        .padding(.horizontal, Theme.Space.xs)
        .padding(.vertical, 3)
        .background(Theme.fillHi, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.5))
    }

    private func iconButton(_ symbol: String, help: String,
                            tint: Color = Theme.textMute,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(tint)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Native macOS share menu, styled to match the other action icons.
    private var shareButton: some View {
        ShareLink(item: shownText) {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textMute)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Share")
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(shownText, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }

    private func saveToDownloads() {
        let fm = FileManager.default
        guard let dir = try? fm.url(for: .downloadsDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: false) else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = f.string(from: message.createdAt)
        let url = dir.appending(path: "message-\(stamp).md")
        guard (try? shownText.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        saved = true
        NSWorkspace.shared.activateFileViewerSelecting([url])
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            saved = false
        }
    }
}

/// Collapsible card for a tool call or result. Initial expansion follows the
/// "toolCallsExpandedByDefault" AppStorage preference; individual cards can still be toggled.
private struct ToolCard: View {
    let title: String
    let detail: String
    /// Explicit language hint for syntax highlighting. Pass nil to auto-detect JSON.
    var language: String? = nil
    @State private var expanded: Bool

    init(title: String, detail: String, language: String? = nil) {
        self.title = title
        self.detail = detail
        self.language = language
        self._expanded = State(initialValue: UserDefaults.standard.bool(forKey: "toolCallsExpandedByDefault"))
    }

    /// Sniffs the content for JSON if no language is supplied.
    private var effectiveLanguage: String? {
        if let language { return language }
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")) ? "json" : nil
    }

    private var lineCount: Int { detail.isEmpty ? 0 : detail.split(separator: "\n", omittingEmptySubsequences: false).count }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            // Capped at ~12 lines with its own scroll: uncapped, a long result (a big
            // directory listing) filled the whole chat when cards open expanded.
            ScrollView {
                ModeloSyntaxHighlighter.shared
                    .highlightCode(detail, language: effectiveLanguage)
                    .font(Theme.code(11))
                    .foregroundStyle(Theme.textDim)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 200)
            .fixedSize(horizontal: false, vertical: true)
        } label: {
            Text(lineCount > 1 ? "\(title) · \(lineCount) lines" : title)
                .font(Theme.code(10))
                .foregroundStyle(Theme.textDim)
        }
        .padding(Theme.Space.s)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).stroke(Theme.line))
    }
}

/// A model's reasoning, collapsed above its answer (#55). The header says "Thinking…"
/// until the answer starts; expanded, the text sits in a capped, scrolling box so a long
/// chain of thought never fills the chat.
private struct ReasoningBlock: View {
    let text: String
    let isThinking: Bool
    @State private var expanded = false
    @AppStorage("messageFontSize") private var messageFontSize: Double = 15
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: Theme.Space.tight) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 8)
                    Image(systemName: "brain")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.Palette.think)
                    Text(isThinking ? "Thinking…" : "Reasoning")
                    Text("· \(Self.wordCount(text)) words")
                        .foregroundStyle(Theme.textFaint)
                        .monospacedDigit()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textDim)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "Hide the model's reasoning" : "Show the model's reasoning")
            .accessibilityLabel(isThinking ? "Thinking" : "Reasoning")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")

            if expanded {
                ScrollView {
                    Text(text)
                        .font(.system(size: messageFontSize * 0.87))
                        .lineSpacing(messageFontSize * 0.2)
                        .foregroundStyle(Theme.textDim)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, Theme.Space.m)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.Palette.think.opacity(0.45)).frame(width: 2)
                }
            }
        }
    }

    /// Words in `s`, counted without building an array (this runs on every flush
    /// while the model thinks).
    static func wordCount(_ s: String) -> Int {
        var count = 0, inWord = false
        for ch in s.unicodeScalars {
            let space = CharacterSet.whitespacesAndNewlines.contains(ch)
            if !space && !inWord { count += 1 }
            inWord = !space
        }
        return count
    }
}

/// An artifact still being written (§2.4): dimmed code in a dashed box so it doesn't
/// read as the final answer, showing only the newest lines in a fixed-height window so
/// the chat doesn't grow with every line. Collapsing it is remembered for later drafts.
private struct ArtifactDraftBox: View {
    let title: String?
    let kind: ArtifactKind
    let code: String
    @AppStorage("artifactDraftCollapsed") private var collapsed = false

    private static let visibleLines = 10

    private var lines: [Substring] { code.isEmpty ? [] : code.split(separator: "\n", omittingEmptySubsequences: false) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { collapsed.toggle() }
            } label: {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.mini)
                    Image(systemName: kind.icon)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textDim)
                    Text("Writing \(title ?? "artifact")…")
                        .font(Theme.metric(12))
                        .foregroundStyle(Theme.textMid)
                        .lineLimit(1)
                    Text("\(kind.label) · \(lines.count) line\(lines.count == 1 ? "" : "s")")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.textFaint)
                    Spacer(minLength: 0)
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textDim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Writing \(title ?? "artifact"), \(lines.count) lines")
            .accessibilityHint(collapsed ? "Shows the code as it's written" : "Hides the code until it's done")

            if !collapsed {
                // Newest lines only, in a box that keeps its height (reservesSpace), with
                // long wrapped lines trimmed from the front so the latest text stays visible.
                Text(lines.suffix(Self.visibleLines).joined(separator: "\n"))
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(Self.visibleLines, reservesSpace: true)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Theme.Space.snug)
        .background(Theme.fill.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
    }
}

/// Inline-only Markdown for text that's still streaming: bold, italics, `code` and links,
/// cheap enough to redo on every flush (full Markdown waits for the finished reply).
enum StreamingMarkdown {
    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// Lets the transcript skip rows that haven't changed. Each chat re-render rebuilds every
/// row with fresh action closures, which made every finished message (long code blocks
/// included) redraw too; while a reply streamed that happened ~20×/s, before streamed text
/// moved into `LiveReply` (#81). Closures are ignored here;
/// the message is compared by identity — edits to its own content still redraw the row
/// through the model's observation tracking, as does a live reply's text.
extension MessageRow: @MainActor Equatable {
    static func == (a: MessageRow, b: MessageRow) -> Bool {
        a.message === b.message
            && a.modelName == b.modelName
            && a.isLiveStreaming == b.isLiveStreaming
            && a.openArtifactID == b.openArtifactID
            && a.live === b.live
    }
}
