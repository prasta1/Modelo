import SwiftUI
import SwiftData

/// The Inspector panel — inference console for the active server.
/// Toggled with ⌘I or the toolbar button. Shown only when a model is picked.
/// `activeModel` is the model the user picked in the chat picker — shown in
/// preference to the server's polled snapshot, which may reflect a different
/// model that LM Studio happened to have loaded at poll time.
struct ConsoleInspector: View {
    let server: Server
    let activeModel: LMStudioModel?
    let snapshot: ModelSnapshot?
    var gpu: GPUSnapshot? = nil
    /// Active conversation's context usage, for the context meter (0 hides it).
    var contextUsed: Int = 0
    var contextWindow: Int = 0

    var body: some View {
        // Column width is set once on the inspector content in ContentView so a
        // data-driven re-render of this subtree can't re-assert (and animate) it.
        ServerRecordsConsole(server: server, activeModel: activeModel, snapshot: snapshot, gpu: gpu,
                             contextUsed: contextUsed, contextWindow: contextWindow)
    }
}

// MARK: - Data container

private struct ServerRecordsConsole: View {
    let server: Server
    let activeModel: LMStudioModel?
    let snapshot: ModelSnapshot?
    let gpu: GPUSnapshot?
    let contextUsed: Int
    let contextWindow: Int
    @Query private var records: [UsageRecord]

    init(server: Server, activeModel: LMStudioModel?, snapshot: ModelSnapshot?, gpu: GPUSnapshot?,
         contextUsed: Int, contextWindow: Int) {
        self.server = server
        self.activeModel = activeModel
        self.snapshot = snapshot
        self.gpu = gpu
        self.contextUsed = contextUsed
        self.contextWindow = contextWindow
        let label = server.label
        _records = Query(
            filter: #Predicate<UsageRecord> { $0.serverLabel == label },
            sort: \UsageRecord.timestamp, order: .reverse
        )
    }

    var body: some View {
        let rollup = InferenceRollup.compute(from: Array(records.prefix(20)).reversed())
        ConsolePanel(server: server, activeModel: activeModel, snapshot: snapshot, gpu: gpu,
                     rollup: rollup, contextUsed: contextUsed, contextWindow: contextWindow)
    }
}

// MARK: - Panel

struct ConsolePanel: View {
    let server: Server
    let activeModel: LMStudioModel?
    let snapshot: ModelSnapshot?
    var gpu: GPUSnapshot? = nil
    let rollup: InferenceRollup
    var contextUsed: Int = 0
    var contextWindow: Int = 0

    /// The model to display — prefer the one the user actually picked in the
    /// chat header over whatever LM Studio happened to report as loaded.
    private var displayModel: LMStudioModel? { activeModel ?? snapshot?.models.first }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Eyebrow(server.label, color: Theme.Palette.inkDim, size: 11)

            // Active model
            Group {
                Eyebrow("Active Model")
                if let model = displayModel {
                    LoadedModelRow(model: model)
                } else {
                    NoModelRow()
                }
            }

            // Context window usage for the active chat.
            if contextWindow > 0 {
                Divider().overlay(Theme.Palette.strokeStrong)
                ContextBar(used: contextUsed, window: contextWindow)
            }

            // Live GPU telemetry for the active server (modelo-tap agent or macmon).
            if let gpu {
                Divider().overlay(Theme.Palette.strokeStrong)
                Eyebrow("GPU")
                HStack(spacing: 20) {
                    miniStat("VRAM", value: String(format: "%.0f/%.0f GB", gpu.vramUsedGB, gpu.vramTotalGB))
                    miniStat("Util", value: String(format: "%.0f%%", gpu.utilPct))
                }
                HStack(spacing: 20) {
                    miniStat("Power", value: String(format: "%.0f W", gpu.powerW))
                    miniStat("Temp", value: String(format: "%.0f°C", gpu.tempC))
                }
            }

            Divider().overlay(Theme.Palette.strokeStrong)

            // Inference stats
            if rollup.requestCount == 0 {
                Text("No requests this session")
                    .font(Theme.metric(11))
                    .foregroundStyle(Theme.Palette.inkFaint)
                    .padding(.vertical, Theme.Space.xs)
                Spacer()
            } else {
                // Tok/s
                MetricStat(
                    label: "Decode Speed · tok/s",
                    last: rollup.lastTokPerSec.map { String(format: "%.0f", $0) },
                    avg:  rollup.avgTokPerSec.map  { String(format: "%.0f", $0) },
                    peak: rollup.peakTokPerSec.map { String(format: "%.0f", $0) }
                )
                if !rollup.tokPerSecHistory.isEmpty {
                    ThroughputChart(values: rollup.tokPerSecHistory)
                        .frame(minHeight: 50, maxHeight: .infinity)
                }

                Divider().overlay(Theme.Palette.stroke)

                // TTFT
                MetricStat(
                    label: "Time to First Token · s",
                    last: rollup.lastTTFTms.map { String(format: "%.2f", Double($0) / 1000) },
                    avg:  rollup.avgTTFTms.map  { String(format: "%.2f", $0 / 1000) },
                    peak: rollup.peakTTFTms.map { String(format: "%.2f", Double($0) / 1000) }
                )
                if !rollup.ttftHistory.isEmpty {
                    TTFTChart(values: rollup.ttftHistory)
                        .frame(minHeight: 50, maxHeight: .infinity)
                }

                Divider().overlay(Theme.Palette.stroke)

                // Per-turn token counts + request count
                HStack(spacing: 20) {
                    miniStat("Requests",   value: "\(rollup.requestCount)")
                    if let p = rollup.lastPromptTokens   { miniStat("Prefill",    value: "\(p)") }
                    if let c = rollup.lastCompletionTokens { miniStat("Completion", value: "\(c)") }
                }
            }
        }
        .padding(Theme.Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.Palette.panel)
    }

    private func miniStat(_ heading: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.hair) {
            Text(heading.uppercased())
                .font(Theme.label(8))
                .tracking(0.8)
                .foregroundStyle(Theme.Palette.inkFaint)
            Text(value)
                .font(Theme.metric(15))
                .foregroundStyle(Theme.Palette.ink)
                .monospacedDigit()
        }
    }
}
