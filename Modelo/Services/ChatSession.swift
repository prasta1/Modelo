import Foundation
import SwiftData

/// Drives one active streaming turn: appends the user message, streams the
/// assistant reply token-by-token, then writes a UsageRecord. Owned by the
/// chat view via @State; observe `isStreaming` / `errorText` for UI.
@Observable
@MainActor
final class ChatSession {
    private(set) var isStreaming = false
    var errorText: String?
    /// True when the last turn failed (server offline, a stream error, the tool-call
    /// limit) — unlike `errorText`, which also carries harmless notices such as dropped
    /// history. Drives the sidebar's red "problem" light.
    private(set) var lastTurnFailed = false
    /// Called on the main actor when a turn finishes replying normally (not after a
    /// user stop or a transport error). The owning view uses it to post a completion
    /// notification when the user isn't watching this chat.
    var onTurnCompleted: (() -> Void)?
    /// Set while a mutating tool call is waiting on the user's approval; the chat view
    /// observes this and shows an approval card. `resume` continues the paused turn.
    var pendingApproval: PendingApproval?
    /// The reply streaming in the current round, or nil between rounds. Its text reaches
    /// `Message.content` only when the round ends (see `LiveReply`).
    private(set) var liveReply: LiveReply?

    /// Default cap on agentic tool rounds per turn, used when a session doesn't
    /// specify one. Mirrors the `globalMaxToolRounds` UserDefaults default.
    nonisolated static let defaultMaxToolRounds = 5
    /// Max agentic tool rounds this turn may run before the loop stops with a
    /// notice. Configurable per session and seeded from the global default
    /// (Settings ▸ Tools); the owning view keeps it in sync with the setting.
    var maxToolRounds: Int
    /// YOLO mode: mutating tool calls run without approval and `maxToolRounds`
    /// is ignored. The owning view pushes the effective value (global OR per-chat).
    /// Flipping it on mid-prompt releases a pending approval as a one-off grant
    /// (`.once`) so turning YOLO off later restores prompting.
    var yoloMode: Bool {
        didSet { if yoloMode && !oldValue { respondToApproval(.once) } }
    }
    /// Identical tool-call rounds in a row before the turn is stopped as stuck.
    static let maxRepeatedRounds = 3
    /// Above this many registered tools, switch to progressive disclosure.
    static let progressiveThreshold = 8
    /// How many relevant tools to pre-select for the model each turn (progressive mode).
    static let preselectLimit = 6
    /// Tools surfaced via find_tools during this turn — callable in later rounds.
    private var revealedTools: Set<String> = []

    /// What the user chose for a pending mutating tool call.
    enum ApprovalDecision: Sendable { case deny, once, session }

    /// A mutating tool call paused for confirmation (file/shell tools).
    struct PendingApproval: Identifiable {
        let id = UUID()
        let toolName: String
        let preview: ToolApprovalPreview
        let resume: @MainActor (ApprovalDecision) -> Void
    }

    /// Tools the user approved for the remainder of this chat session ("approve for
    /// session"), so they run without prompting again until the chat is reopened.
    private var sessionApprovedTools: Set<String> = []

    /// Resolve the pending approval with the user's decision (from the approval card).
    func respondToApproval(_ decision: ApprovalDecision) {
        let pending = pendingApproval
        pendingApproval = nil
        pending?.resume(decision)
    }

    /// Deny and clear a pending approval (e.g. when the turn is cancelled mid-prompt),
    /// so the suspended `requestApproval` continuation always resumes.
    private func cancelPendingApproval() {
        let pending = pendingApproval
        pendingApproval = nil
        pending?.resume(.deny)
    }

    /// Suspend until the user approves/denies a mutating tool call. Returns whether to
    /// proceed, and remembers session-wide approvals so we don't ask again.
    private func requestApproval(toolName: String, preview: ToolApprovalPreview) async -> Bool {
        if yoloMode { return true }
        let key = Self.grantKey(toolName: toolName, preview: preview)
        if sessionApprovedTools.contains(key) { return true }
        let decision = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<ApprovalDecision, Never>) in
                pendingApproval = PendingApproval(toolName: toolName, preview: preview) { cont.resume(returning: $0) }
            }
        } onCancel: {
            // A cancelled turn won't resume the continuation on its own — deny the pending
            // approval so streaming can't wedge behind an abandoned continuation.
            Task { @MainActor in self.cancelPendingApproval() }
        }
        // "Approve for session" is deliberately NOT honored for the shell tool: one grant
        // must never authorize every later command. Writes/edits stay workspace-scoped;
        // an MCP grant is keyed to its server + tool, so it can't leak to a same-named
        // built-in (or vice versa).
        if decision == .session && preview.allowsSessionGrant { sessionApprovedTools.insert(key) }
        return decision != .deny
    }

    /// What a session grant is remembered under: the preview's server-qualified key for
    /// MCP tools, else the tool name.
    nonisolated static func grantKey(toolName: String, preview: ToolApprovalPreview) -> String {
        preview.grantKey ?? toolName
    }

    private let client: any ChatProvider
    private let context: ModelContext
    private let recorder: UsageRecorder
    private let keychain: KeychainStore
    private let registry: ToolRegistry
    /// Produces the text appended to every request's system prompt (e.g. the artifact
    /// instructions §2.4, the memory index). Re-evaluated at the top of every round so
    /// a memory saved mid-turn — or edited in Settings — is in the prompt next round
    /// without rebuilding the session. The argument is whether tools are offered this
    /// request, so the suffix can drop call-these-tools phrasing when they aren't; the
    /// second is whether this turn goes to a cloud endpoint.
    private let systemSuffix: @MainActor (_ toolsActive: Bool, _ cloud: Bool) -> String?
    /// Per-tool treatment on cloud turns, keyed by tool name (e.g. memory tools).
    private let cloudPolicy: [String: CloudToolPolicy]
    /// The best-effort title run, tracked so it can be cancelled when the view
    /// goes away (e.g. the user switches conversations mid-titling).
    private var titleTask: Task<Void, Never>?
    /// True while a title run is going, so a fast second turn doesn't start another.
    private var titleInFlight = false

    init(client: any ChatProvider, context: ModelContext, recorder: UsageRecorder,
         keychain: KeychainStore = KeychainStore(),
         registry: ToolRegistry = ToolRegistry([]),
         systemSuffix: @escaping @MainActor (Bool, Bool) -> String? = { _, _ in nil },
         cloudPolicy: [String: CloudToolPolicy] = [:],
         maxToolRounds: Int = defaultMaxToolRounds,
         yoloMode: Bool = false) {
        self.client = client
        self.context = context
        self.recorder = recorder
        self.keychain = keychain
        self.registry = registry
        self.systemSuffix = systemSuffix
        self.cloudPolicy = cloudPolicy
        self.maxToolRounds = maxToolRounds
        self.yoloMode = yoloMode
    }

    /// Sends `text` in `conversation`, routed to `server`. Runs the agentic loop:
    /// streams a reply, and if the model requests tools, executes them and re-streams
    /// (capped at `maxToolRounds`) until a final answer. Pass `serverOnline:false` to
    /// short-circuit with an inline error; `modelSupportsTools` gates tool offering.
    /// Pass `replacing:` an existing user message to fork a new sibling branch under
    /// the same parent (edit & resend); otherwise the new turn extends the active
    /// path linearly. Editing a root turn falls back to a linear append (§1.2 keeps
    /// root branching out of scope).
    func send(_ text: String, attachments: [MessageAttachment] = [],
              in conversation: Conversation, server: Server,
              serverOnline: Bool = true, modelSupportsTools: Bool = false,
              sampling: SamplingParams = SamplingParams(),
              contextWindow: Int = 0,
              skill: AgentSkill? = nil,
              replacing edited: Message? = nil) async {
        errorText = nil
        lastTurnFailed = false
        guard serverOnline else {
            errorText = "\(server.label) is offline — can't send right now."
            lastTurnFailed = true
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A bare `/skill` has no typed text but is still a real turn.
        guard !trimmed.isEmpty || !attachments.isEmpty || skill != nil else { return }

        let userMsg = Message(role: .user, content: trimmed)
        if !attachments.isEmpty { userMsg.attachmentsJSON = attachments.json }
        if let skill {
            userMsg.skillName = skill.name
            userMsg.skillInstructions = skill.promptInstructions
        }
        if let edited, edited.parent != nil {
            conversation.branch(userMsg, asSiblingOf: edited)
        } else {
            conversation.appendToPath(userMsg)
        }
        // Name the chat from its opening message right away. A stopped reply, a model
        // ejected mid-title or a failed first turn would otherwise leave it as
        // "New Chat"; the model-written title replaces this one when it arrives.
        if (conversation.title ?? "").isEmpty {
            let provisional = Self.provisionalTitle(from: trimmed)
            if !provisional.isEmpty { conversation.title = provisional }
        }
        context.saveOrLog()

        // A skill that ships scripts can't be followed without a shell; say how to get
        // one instead of leaving the model to apologize. The turn still runs.
        if let skill, skill.hasScripts {
            if !modelSupportsTools {
                errorText = "The \"\(skill.name)\" skill runs scripts, but \(Self.noToolsReason(conversation.modelID))"
            } else if !(toolsActive(modelSupportsTools: true, conversation: conversation) && registry.has("bash")) {
                errorText = "The \"\(skill.name)\" skill runs scripts, but the bash tool isn't available in this chat. "
                    + "Turn on Settings ▸ Filesystem tools ▸ Allow the bash tool and check the chat's Tools toggle, then reopen the chat."
            }
        }

        await runTurn(in: conversation, server: server,
                      modelSupportsTools: modelSupportsTools, sampling: sampling,
                      contextWindow: contextWindow,
                      firstAssistant: nil, titleOnFirstExchange: true)
    }

    /// Re-runs an assistant turn as a new sibling branch under the same parent
    /// (§1.3). The previous turn is preserved on its own branch and stays reachable
    /// via the ◀ k/n ▶ control.
    func regenerate(_ target: Message, in conversation: Conversation, server: Server,
                    serverOnline: Bool = true, modelSupportsTools: Bool = false,
                    sampling: SamplingParams = SamplingParams(),
                    contextWindow: Int = 0) async {
        errorText = nil
        lastTurnFailed = false
        guard serverOnline else {
            errorText = "\(server.label) is offline — can't regenerate right now."
            lastTurnFailed = true
            return
        }
        guard target.role == .assistant else { return }

        // Fork an empty assistant sibling and stream into it; its active path walks
        // back through the same user parent, so the model re-answers the same prompt.
        let fresh = Message(role: .assistant, content: "")
        conversation.branch(fresh, asSiblingOf: target)
        context.saveOrLog()

        await runTurn(in: conversation, server: server,
                      modelSupportsTools: modelSupportsTools, sampling: sampling,
                      contextWindow: contextWindow,
                      firstAssistant: fresh, titleOnFirstExchange: false)
    }

    /// Re-runs a failed turn: when the active path ends on a user message (the reply
    /// errored and its empty assistant was dropped), streams a fresh answer to it.
    /// No-ops otherwise, so it never duplicates a turn that already has a reply.
    func retry(in conversation: Conversation, server: Server,
               serverOnline: Bool = true, modelSupportsTools: Bool = false,
               sampling: SamplingParams = SamplingParams(),
               contextWindow: Int = 0) async {
        errorText = nil
        lastTurnFailed = false
        guard serverOnline else {
            errorText = "\(server.label) is offline — can't retry right now."
            lastTurnFailed = true
            return
        }
        guard conversation.activePath().last?.role == .user else { return }
        await runTurn(in: conversation, server: server,
                      modelSupportsTools: modelSupportsTools, sampling: sampling,
                      contextWindow: contextWindow,
                      firstAssistant: nil, titleOnFirstExchange: true)
    }

    /// The shared agentic streaming loop, run into the conversation's active path:
    /// streams an assistant reply, executes any requested tools and re-streams (capped
    /// at `maxToolRounds`), then records telemetry. `firstAssistant`, when non-nil, is
    /// streamed into on the first round (regenerate passes its pre-branched sibling);
    /// otherwise a fresh assistant is appended each round. The user turn must already
    /// be on the active path.
    /// Why a model gets no tools when its server declares capabilities without them
    /// (llama-swap / LM Studio metadata), phrased with the fix.
    static func noToolsReason(_ modelID: String) -> String {
        "\(modelID)'s server doesn't list tool support for it, so Modelo sends it no tools. "
            + "Add tools to the model's capabilities on its server, or pick a model tagged \"tools\"."
    }

    /// Whether this chat's turns offer tools to the model at all.
    private func toolsActive(modelSupportsTools: Bool, conversation: Conversation) -> Bool {
        // Global tools toggle (Settings ▸ Tools); defaults on when unset.
        let globalToolsEnabled = UserDefaults.standard.object(forKey: "toolsGloballyEnabled") as? Bool ?? true
        return globalToolsEnabled && modelSupportsTools && conversation.toolsEnabled && !registry.isEmpty
    }

    private func runTurn(in conversation: Conversation, server: Server,
                         modelSupportsTools: Bool,
                         sampling: SamplingParams,
                         contextWindow: Int,
                         firstAssistant: Message?,
                         titleOnFirstExchange: Bool) async {
        isStreaming = true
        defer { isStreaming = false; liveReply = nil }

        // Summarize older turns first if the chat is near the window (§1.5).
        await compactIfNeeded(conversation, server: server, contextWindow: contextWindow)

        let endpoint = Endpoint(server: server, keychain: keychain)
        // Decided per turn from the server actually sent to, so a chat switched from a
        // local model to a cloud one is covered without rebuilding the session.
        let cloud = !server.kind.isLocal
        let withheld: Set<String> = cloud ? Set(cloudPolicy.filter { $0.value == .withhold }.keys) : []
        let toolsActive = self.toolsActive(modelSupportsTools: modelSupportsTools, conversation: conversation)
        // Progressive disclosure (large tool sets): show only the most relevant tools for
        // this request + a find_tools meta-tool, so a small model isn't drowned in specs.
        let progressive = toolsActive && registry.count > Self.progressiveThreshold
        let queryText = conversation.activePath().last { $0.role == .user }?.content ?? ""
        revealedTools.removeAll()

        let start = Date()
        var firstTokenAt: Date?
        var lastPromptTokens = 0
        var lastCompletionTokens = 0
        var totalCompletionTokens = 0
        var round = 0
        // Consecutive rounds whose calls (names + arguments) were identical: a model
        // stuck re-reading one file would otherwise loop until the round cap, or forever in YOLO.
        var lastCallSignature = ""
        var repeatedRounds = 0
        var lastAssistant: Message?
        var pendingAssistant = firstAssistant

        while true {
            // User-initiated stop before a new round: don't start another stream.
            if Task.isCancelled { break }
            let assistant: Message
            if let supplied = pendingAssistant {
                // Regenerate's pre-branched sibling is the active leaf already.
                assistant = supplied
                pendingAssistant = nil
            } else {
                assistant = Message(role: .assistant, content: "")
                conversation.appendToPath(assistant)
            }
            lastAssistant = assistant
            context.saveOrLog()

            var toolCalls: [ToolCall] = []
            var roundCompletion = 0
            // Streamed text collects here, not in `assistant.content` (#81).
            let live = LiveReply(message: assistant)
            liveReply = live
            // Buffer incoming tokens and flush to the observable reply at ~20fps rather
            // than on every character. This prevents SwiftUI from scheduling a full
            // layout pass for each token, which was the primary source of latency.
            var pendingContent = ""
            var pendingReasoning = ""
            do {
                // Active root→leaf path with any compaction applied: the system prompt
                // carries the summary, and only post-cutoff turns are sent (§1.5). The
                // just-appended empty assistant is dropped by wireKeep.
                let wire = conversation.wireContext()
                let toolSpecs = activeToolSpecs(active: toolsActive, progressive: progressive, query: queryText)
                    .map { $0.filter { !withheld.contains($0.function.name) } }
                let system = [wire.system, systemSuffix(toolsActive, cloud)]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                let stream = client.streamChat(
                    endpoint: endpoint, modelID: conversation.modelID,
                    messages: wire.messages.filter(wireKeep),
                    systemPrompt: system,
                    sampling: sampling,
                    tools: toolSpecs?.isEmpty == true ? nil : toolSpecs)
                var lastFlushDate: Date? = nil
                for try await event in stream {
                    // User-initiated stop (the wrapping Task was cancelled): keep what
                    // streamed so far and stop consuming. Dropping the stream iterator
                    // triggers the client's `onTermination`, cancelling the network task.
                    if Task.isCancelled { break }
                    switch event {
                    case .delta(let t):
                        if firstTokenAt == nil { firstTokenAt = Date() }
                        pendingContent += t
                        let now = Date()
                        // Flush immediately on the first token (preserves TTFT), then
                        // throttle to ~20fps to batch subsequent tokens into fewer redraws.
                        let shouldFlush = lastFlushDate == nil
                            || now.timeIntervalSince(lastFlushDate!) >= 0.05
                        if shouldFlush {
                            live.appendReasoning(pendingReasoning)
                            pendingReasoning = ""
                            // A finished artifact is saved at once so the panel can open it.
                            if live.append(pendingContent) { assistant.content = live.text }
                            pendingContent = ""
                            lastFlushDate = now
                        }
                    case .reasoning(let t):
                        // Reasoning tokens are generated tokens, counted in the server's
                        // completion total: they start the decode clock (#55). Before,
                        // a thinking model's tok/s left the thinking time out.
                        if firstTokenAt == nil { firstTokenAt = Date() }
                        pendingReasoning += t
                        let now = Date()
                        if lastFlushDate == nil || now.timeIntervalSince(lastFlushDate!) >= 0.05 {
                            live.appendReasoning(pendingReasoning)
                            pendingReasoning = ""
                            lastFlushDate = now
                        }
                    case .usage(let p, let c):
                        lastPromptTokens = p; roundCompletion = c
                    case .toolCalls(let cs):
                        toolCalls = cs
                    case .notice(let text):
                        // Reuses the chat banner; it's cleared at the start of each turn.
                        errorText = text
                    }
                }
                // Flush any tokens buffered since the last 50ms window, then save the
                // round's text into the message once (also reached on a user stop).
                commit(live, pending: pendingContent, pendingReasoning: pendingReasoning)
            } catch {
                // Keep whatever streamed before the failure.
                commit(live, pending: pendingContent, pendingReasoning: pendingReasoning)
                // Name the server and model: the message alone can't be traced back
                // to an endpoint, and provider wording ("User not found.") gives no
                // hint which one answered.
                Log.chat.error("""
                    Turn failed on \(server.label, privacy: .public) \
                    model=\(conversation.modelID, privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """)
                errorText = (error as? ClientError)?.errorDescription ?? error.localizedDescription
                lastTurnFailed = true
                if assistant.content.isEmpty && assistant.reasoning == nil && assistant.toolCallsJSON == nil {
                    conversation.dropLeaf(assistant)
                    context.delete(assistant)
                }
                context.saveOrLog()
                return
            }

            totalCompletionTokens = max(totalCompletionTokens, roundCompletion)
            lastCompletionTokens = roundCompletion

            // Stopped mid-stream: don't execute tools or start another round.
            if Task.isCancelled { break }

            // Fallback: recover tool calls the model emitted as text (common on local
            // models whose template doesn't produce native tool_calls), and strip the
            // raw markup from what we display.
            if toolCalls.isEmpty && !toolsActive && ToolCallParser.looksLikeAttempt(assistant.content) {
                // Tools were never offered, yet the model wrote a call anyway.
                errorText = "The model tried to use a tool, but tools are off for it, so nothing ran. "
                    + (modelSupportsTools ? "Check the chat's Tools toggle and Settings ▸ Tools." : Self.noToolsReason(conversation.modelID))
                lastTurnFailed = true
            } else if toolCalls.isEmpty && toolsActive {
                let (parsed, cleaned) = ToolCallParser.extract(from: assistant.content)
                if !parsed.isEmpty {
                    toolCalls = parsed
                    assistant.content = cleaned
                } else if ToolCallParser.looksLikeAttempt(assistant.content) {
                    // Otherwise the raw markup reads as a confused answer, not a failed action.
                    errorText = "The model tried to use a tool, but Modelo couldn't read the request, so nothing ran. "
                        + "Try again, or pick a model with native tool calling."
                    lastTurnFailed = true
                }
            }
            if toolCalls.isEmpty { break }   // model produced a final answer

            let signature = toolCalls.map { "\($0.name)\u{1}\($0.arguments)" }.joined(separator: "\u{2}")
            repeatedRounds = signature == lastCallSignature ? repeatedRounds + 1 : 1
            lastCallSignature = signature
            if repeatedRounds >= Self.maxRepeatedRounds {
                // Stop before running it a third time; the calls aren't recorded, so the
                // chat doesn't carry calls without results into the next send.
                let names = Set(toolCalls.map(\.name)).sorted().joined(separator: ", ")
                errorText = "The model called \(names) with the same arguments \(repeatedRounds) times in a row, so Modelo stopped the turn. "
                    + "Tell it what to do differently, or start a new chat."
                lastTurnFailed = true
                break
            }

            assistant.toolCallsJSON = toolCalls.json
            for call in toolCalls {
                if Task.isCancelled { break }
                // find_tools is a synthetic meta-tool: reveal the matching tools so they
                // become callable next round, and return their briefs (handled here, not
                // via the registry).
                if call.name == FindToolsTool.toolName {
                    appendToolResult(revealTools(matching: call.arguments, withheld: withheld), call: call, in: conversation)
                    continue
                }
                if withheld.contains(call.name) {
                    appendToolResult("Error: unknown tool \"\(call.name)\".", call: call, in: conversation)
                    continue
                }
                // Mutating tools (write/edit/bash) pause for the user's approval, as do
                // tools whose result a cloud endpoint would receive.
                let cloudPreview = cloud && cloudPolicy[call.name] == .approve
                    ? ToolApprovalPreview(kind: .cloud, title: "Send \(call.name) result to \(server.label)",
                                          detail: MCPTool.prettyArguments(call.arguments))
                    : nil
                if let preview = registry.approvalPreview(name: call.name, argumentsJSON: call.arguments) ?? cloudPreview {
                    let approved = await requestApproval(toolName: call.name, preview: preview)
                    if Task.isCancelled { break }
                    if !approved {
                        appendToolResult("The user declined to run \(call.name).", call: call, in: conversation)
                        continue
                    }
                }
                let result = await registry.execute(name: call.name, argumentsJSON: call.arguments)
                appendToolResult(result, call: call, in: conversation)
            }
            context.saveOrLog()

            round += 1
            if !yoloMode && round >= maxToolRounds {
                errorText = "Reached the tool-call limit (\(maxToolRounds)) for this turn."
                lastTurnFailed = true
                break
            }
        }

        // Stopped mid-stream: persist whatever streamed (drop an empty trailing
        // bubble) and skip telemetry/titling — a partial turn has no meaningful
        // usage frame.
        if Task.isCancelled {
            if let last = lastAssistant, last.content.isEmpty, last.reasoning == nil, last.toolCallsJSON == nil {
                conversation.dropLeaf(last)
                context.delete(last)
            }
            context.saveOrLog()
            return
        }

        // An empty final reply reads as a hang; say it ended. A model can spend its whole
        // reply reasoning: that reasoning is kept and shown, but there's no answer.
        if errorText == nil, let last = lastAssistant, last.toolCallsJSON == nil,
           ReasoningText.split(last.content).answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorText = "The model ended its turn without replying (it may have spent the whole reply thinking). "
                + "Say \"continue\" to nudge it; if it keeps happening, start a new chat so it has more room."
            lastTurnFailed = true
        }

        // Two speeds, because servers disagree on which one "tok/s" means and this
        // formula has flipped between them before:
        // - decode: first token → stream end, excluding prefill and TTFT. Matches the
        //   benchmark and the "Decode Speed" labels in the console, stats and reports.
        // - end-to-end: send → stream end, so prefill and TTFT are folded in — what
        //   the user actually waits for. Shown beside decode on the reply only.
        let end = Date()
        let decodeStart = firstTokenAt ?? start
        let tps = UsageMath.tokensPerSecond(completionTokens: totalCompletionTokens,
                                            elapsed: end.timeIntervalSince(decodeStart))
        let endToEndTps = UsageMath.tokensPerSecond(completionTokens: totalCompletionTokens,
                                                    elapsed: end.timeIntervalSince(start))
        let ttft = UsageMath.millis(decodeStart.timeIntervalSince(start))
        lastAssistant?.tokenCount = totalCompletionTokens
        lastAssistant?.tokensPerSecond = tps
        lastAssistant?.endToEndTokensPerSecond = endToEndTps
        conversation.contextTokensUsed = lastPromptTokens + lastCompletionTokens
        // Re-encode the active leaf now that the message has a permanent
        // persistentModelID (the id assigned before the first save was temporary),
        // so branch navigation resolves it instead of falling back to date order.
        if let lastAssistant { conversation.activeLeaf = lastAssistant }
        context.saveOrLog()

        recorder.record(
            modelID: conversation.modelID, serverLabel: server.label,
            promptTokens: lastPromptTokens, completionTokens: totalCompletionTokens,
            tokensPerSecond: tps, ttftMillis: ttft
        )

        // Once a reply completes, replace a missing or provisional title with a short
        // model-written one in a separate run. Detached so it never blocks the input or
        // flips `isStreaming`; best-effort, and retried on later turns until one lands.
        // Skipped on regenerate — a re-run isn't a new exchange.
        if titleOnFirstExchange, !titleInFlight, Self.needsModelTitle(conversation) {
            titleInFlight = true
            titleTask = Task {
                await generateTitle(for: conversation, server: server)
                titleInFlight = false
            }
        }

        // The reply landed — let the view surface a notification if the user has
        // moved on to another chat or app (reached only on normal completion).
        onTurnCompleted?()
    }

    /// Ends a round's live reply: appends the last buffered tokens and writes the text
    /// into its message, the only mid-turn write of `Message.content` besides a closed
    /// artifact (see `LiveReply`). Clearing `liveReply` hands the row back to the message.
    private func commit(_ live: LiveReply, pending: String, pendingReasoning: String = "") {
        live.appendReasoning(pendingReasoning)
        live.append(pending)
        if live.message.content != live.text { live.message.content = live.text }
        let reasoning = live.reasoning.isEmpty ? nil : live.reasoning
        if live.message.reasoning != reasoning { live.message.reasoning = reasoning }
        if liveReply === live { liveReply = nil }
    }

    /// Cancels the in-flight title run, if any. Called when the owning view goes
    /// away so a best-effort title never outlives its conversation.
    func cancelPendingWork() {
        titleTask?.cancel()
        titleTask = nil
        // Release a turn paused on an approval prompt so its continuation can't leak.
        respondToApproval(.deny)
    }

    /// Tool specs to offer this round: nil when inactive; the full set in normal mode;
    /// or a relevance-pre-selected subset ∪ already-revealed tools + find_tools when the
    /// registry is large (progressive disclosure).
    private func activeToolSpecs(active: Bool, progressive: Bool, query: String) -> [ToolSpec]? {
        guard active else { return nil }
        guard progressive else { return registry.specs() }
        // Pinned (always-visible) tools ride along for free — keep them out of the
        // selector so they don't spend preselect slots meant for query-relevant tools.
        let pinned = registry.alwaysVisibleNames()
        let catalog = registry.catalog().filter { !pinned.contains($0.name) }
        let preselected = ToolSelector.select(catalog: catalog, query: query, limit: Self.preselectLimit)
        let names = Set(preselected).union(revealedTools).union(pinned)
        return registry.specs(named: names) + [ToolSpec(FindToolsTool())]
    }

    /// Handle a find_tools call: record the matching tools as revealed (so they become
    /// callable next round) and return their briefs for the model. `withheld` tools
    /// (cloud policy) are left out, since calling them would only fail.
    private func revealTools(matching argumentsJSON: String, withheld: Set<String>) -> String {
        struct Q: Decodable { let query: String }
        let query = (try? JSONDecoder().decode(Q.self, from: Data(argumentsJSON.utf8)))?.query ?? ""
        let catalog = registry.catalog().filter { !withheld.contains($0.name) }
        let matches = ToolSelector.select(catalog: catalog, query: query, limit: 8)
            .filter { $0 != FindToolsTool.toolName }
        revealedTools.formUnion(matches)
        let briefs = catalog
            .filter { matches.contains($0.name) }
            .map { "- \($0.name): \($0.description)" }
            .joined(separator: "\n")
        return briefs.isEmpty ? "No matching tools found." : "These tools are now available to call:\n\(briefs)"
    }

    /// Append a tool's result onto the active path as a `.tool` message.
    private func appendToolResult(_ content: String, call: ToolCall, in conversation: Conversation) {
        let toolMsg = Message(role: .tool, content: content)
        toolMsg.toolCallID = call.id
        toolMsg.toolName = call.name
        conversation.appendToPath(toolMsg)
    }

    /// Auto-compaction (§1.5): when enabled and the active path's estimated tokens
    /// exceed `compactThreshold × contextWindow`, summarize everything except the most
    /// recent `compactKeep` turns into `conversation.summary` via a separate
    /// non-streaming model run. Best-effort and idempotent-ish — re-summarizes the
    /// whole prefix each time it fires (simpler than incremental; fine for v1).
    private func compactIfNeeded(_ conversation: Conversation, server: Server, contextWindow: Int) async {
        guard conversation.autoCompact, contextWindow > 0 else { return }
        let path = conversation.activePath().filter(wireKeep)
        let estimate = TokenEstimator.estimate(path) + TokenEstimator.estimate(conversation.summary ?? "")
        guard Double(estimate) > (conversation.compactThresholdPct ?? 0.85) * Double(contextWindow) else { return }
        _ = await performCompaction(conversation, server: server)
    }

    /// Outcome of a manual `/compact`.
    enum CompactionOutcome: Equatable { case compacted(turns: Int), nothingToCompact, failed }

    /// Force-summarize older turns now (manual `/compact`), ignoring the auto threshold.
    func compact(_ conversation: Conversation, server: Server) async -> CompactionOutcome {
        await performCompaction(conversation, server: server)
    }

    /// Shared summarization: fold everything except the most recent `compactKeepRecent`
    /// turns of the active path into `conversation.summary` via a separate model run.
    @discardableResult
    private func performCompaction(_ conversation: Conversation, server: Server) async -> CompactionOutcome {
        let path = conversation.activePath().filter(wireKeep)
        let toSummarize = path.dropLast(conversation.compactKeepRecent ?? 8)
        guard let cutoff = toSummarize.last else { return .nothingToCompact }

        let transcript = toSummarize
            .map { "\($0.role.rawValue.uppercased()): \($0.content)" }
            .joined(separator: "\n\n")
        let system = """
        You compress conversations. Summarize the transcript into a concise summary \
        that preserves key facts, decisions, names, code, and unresolved questions so \
        the assistant can continue seamlessly. Reply with only the summary.
        """
        let prior = conversation.summary.map { "Existing summary:\n\($0)\n\n---\n\n" } ?? ""
        let prompt = Message(role: .user, content: prior + transcript)

        var raw = ""
        do {
            let stream = client.streamChat(
                endpoint: Endpoint(server: server, keychain: keychain), modelID: conversation.modelID,
                messages: [prompt], systemPrompt: system,
                sampling: SamplingParams(temperature: 0.3), tools: nil)
            for try await event in stream {
                if Task.isCancelled { return .failed }
                if case .delta(let t) = event { raw += t }
            }
        } catch {
            Log.chat.error("Compaction stream failed: \(error.localizedDescription, privacy: .public)")
            return .failed  // best-effort; leave the conversation uncompacted
        }

        let summary = ChatSession.stripReasoning(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty, conversation.modelContext != nil else { return .failed }
        conversation.summary = summary
        conversation.summaryThrough = cutoff
        context.saveOrLog()
        return .compacted(turns: toSummarize.count)
    }

    /// Drops a leading `<think>…</think>` reasoning block (reasoning models emit one
    /// before the answer). Shared by titling, compaction, and export — pure, so
    /// `nonisolated` to call off the main actor.
    nonisolated static func stripReasoning(_ raw: String) -> String {
        guard let r = raw.range(of: "</think>", options: .backwards) else { return raw }
        return String(raw[r.upperBound...])
    }

    /// Asks the same model for a concise title based on the opening user message,
    /// then writes it to `conversation.title`. Silent on failure — the sidebar
    /// falls back to "New Chat" until (and unless) this succeeds.
    private func generateTitle(for conversation: Conversation, server: Server) async {
        // First user turn with text: a bare `/skill` opener has none (§3.7).
        let opener = conversation.messages
            .sorted { $0.createdAt < $1.createdAt }
            .first { $0.role == .user && !$0.content.isEmpty }?.content ?? ""
        guard !opener.isEmpty else { return }

        // A transient (un-inserted) prompt — never persisted, just fed to the model.
        let prompt = Message(role: .user, content: String(opener.prefix(600)))
        let system = """
        Generate a short, specific title (3 to 6 words) for a conversation that \
        opens with the following message. Reply with ONLY the title — no quotes, \
        no preamble, no trailing punctuation.
        """

        var raw = ""
        do {
            let stream = client.streamChat(
                endpoint: Endpoint(server: server, keychain: keychain), modelID: conversation.modelID,
                messages: [prompt], systemPrompt: system,
                sampling: SamplingParams(temperature: 0.3),
                tools: nil
            )
            for try await event in stream {
                if case .delta(let t) = event { raw += t }
            }
        } catch {
            Log.chat.error("Title generation stream failed: \(error.localizedDescription, privacy: .public)")
            return // best-effort; leave untitled
        }

        let title = Self.cleanTitle(raw)
        guard !title.isEmpty else { return }
        // Bail if cancelled or the conversation was deleted mid-run: a deleted
        // @Model loses its `modelContext`, and writing to it would be pointless.
        // Also bail if the chat was renamed meanwhile — never overwrite a chosen title.
        guard !Task.isCancelled, conversation.modelContext != nil,
              Self.needsModelTitle(conversation) else { return }
        conversation.title = title
        context.saveOrLog()
    }

    /// A stand-in title taken from an opening message: its first line, at most six
    /// words and 40 characters, without trailing punctuation.
    /// - Parameter opener: the chat's first user message.
    /// - Returns: the title, or "" when there is nothing usable (e.g. attachments only).
    static func provisionalTitle(from opener: String) -> String {
        let line = opener.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let words = line.split(separator: " ").prefix(6).joined(separator: " ")
        var s = String(words.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = s.last, ".!?,;:".contains(last) { s.removeLast() }
        return s
    }

    /// Whether the chat still lacks a title that a person or a model chose: it has
    /// none, or only the provisional one derived from its opening message.
    /// - Parameter conversation: the chat to inspect.
    /// - Returns: true when a model-written title may be set.
    static func needsModelTitle(_ conversation: Conversation) -> Bool {
        guard let title = conversation.title, !title.isEmpty else { return true }
        let opener = conversation.messages.sorted { $0.createdAt < $1.createdAt }
            .first { $0.role == .user && !$0.content.isEmpty }?.content ?? ""
        return title == provisionalTitle(from: opener)
    }

    /// Normalizes a model's title output: drops any `<think>…</think>` reasoning,
    /// takes the first line, strips wrapping quotes and trailing punctuation, and
    /// caps the length so the sidebar stays tidy.
    static func cleanTitle(_ raw: String) -> String {
        // Reasoning models (qwen3, deepseek-r, …) emit a think block first.
        var s = stripReasoning(raw)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.split(separator: "\n").first.map(String.init) ?? s
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = s.last, ".!?,;:".contains(last) { s.removeLast() }
        let words = s.split(separator: " ")
        if words.count > 8 { s = words.prefix(8).joined(separator: " ") }
        return String(s.prefix(60))
    }

    /// Which persisted messages go on the wire: tool results and assistant tool-call
    /// messages always (even with empty content); plain messages only when non-empty.
    private func wireKeep(_ m: Message) -> Bool {
        if m.role == .tool { return true }
        if m.role == .assistant && m.toolCallsJSON != nil { return true }
        return !m.wireContent.isEmpty
    }
}
