import Foundation

/// The NEW and POPULAR badges in the Models catalog (#18).
enum ModelBadges {
    /// How long after release a model counts as new.
    static let newFor: TimeInterval = 60 * 24 * 60 * 60

    /// Listed by its provider in the last `newFor`. Only providers whose list carries a
    /// release date (OpenRouter's `created`) can mark a model new; local models never are.
    static func isNew(_ model: LMStudioModel, now: Date) -> Bool {
        guard let created = model.createdAt else { return false }
        let age = now.timeIntervalSince(created)
        return age >= -24 * 60 * 60 && age < newFor   // a day of clock skew is still "new"
    }

    /// Model families people reach for first, by OpenRouter-style id prefix. Hand-picked:
    /// no provider publishes popularity, so this is a judgment call and goes stale. Keep
    /// it short, list families rather than versions, and review it each quarter.
    /// Last reviewed 2026-12.
    static let popularFamilies: [String] = [
        "anthropic/claude-opus",
        "anthropic/claude-sonnet",
        "openai/gpt-5",
        "google/gemini-2.5-pro",
        "google/gemini-3",
        "deepseek/deepseek-chat",
        "deepseek/deepseek-r1",
        "x-ai/grok-4",
        "moonshotai/kimi-k2",
        "qwen/qwen3-coder",
    ]

    /// True when the model's id starts with one of `popularFamilies`.
    static func isPopular(_ model: LMStudioModel) -> Bool {
        let id = model.id.lowercased()
        return popularFamilies.contains { id.hasPrefix($0) }
    }
}
