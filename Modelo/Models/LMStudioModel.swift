//
//  LMStudioModel.swift
//  Modelo
//
//  Created by Patrick Ruster on 5/14/26.
//

import Foundation

/// Represents a model from LM Studio — `/api/v0/models` populates the rich fields;
/// `/v1/models` only provides `id` and `object`. Not persisted.
struct LMStudioModel: Identifiable, Decodable, Hashable {
    let id: String
    /// API-reported object type. Embedding models report "embedding"; chat models report "model".
    let object: String?

    // MARK: Enhanced fields (/api/v0/models). Absent when falling back to /v1/models.

    /// `"llm"`, `"vlm"`, or `"embeddings"` from the LM Studio REST API.
    let type: String?
    /// Architecture family, e.g. `"qwen2"`, `"llama"`, `"gemma3"`.
    let arch: String?
    /// Quantization label, e.g. `"Q4_K_M"`, `"MLX 4bit"`.
    let quantization: String?
    /// `"loaded"`, `"not-loaded"`. nil means unknown.
    var state: String?
    /// Maximum context the model can hold. `var` so `ModelsResponse` can fill it from
    /// the field names other backends use (see `ContextFields`).
    var maxContextLength: Int?
    /// Publisher / organization, e.g. `"mlx-community"`, `"lmstudio-community"`.
    let publisher: String?
    /// Context length the model is currently loaded with (`loaded_context_length`), when reported.
    /// `var` so the live monitor overlay can refresh it as models load and unload.
    var loadedContextLength: Int?
    /// The context actually available: what the model is loaded with when known,
    /// otherwise the most it supports. A model loaded at 64K reports 64K here even
    /// when it declares 393K.
    var contextWindow: Int? { loadedContextLength ?? maxContextLength }

    /// Context for display. While loaded below its maximum it names both, so the
    /// loaded figure can't be misread as "used so far": `"131K loaded, 393K max"`
    /// (`compact`: `"131K / 393K max"`). Otherwise just the maximum, `"393K"`.
    ///
    /// - Parameter compact: Short form for tight rows such as the picker.
    /// - Returns: The label, or nil when the API reports no maximum.
    func contextDisplay(compact: Bool = false) -> String? {
        guard let max = maxContextLength else { return nil }
        guard let loaded = loadedContextLength, loaded != max else { return Self.tokenLabel(max) }
        let l = Self.tokenLabel(loaded), m = Self.tokenLabel(max)
        return compact ? "\(l) / \(m) max" : "\(l) loaded, \(m) max"
    }

    /// Tooltip explaining a below-maximum load; nil when there's nothing to explain.
    var contextHelp: String? {
        guard let max = maxContextLength, let loaded = loadedContextLength, loaded != max else { return nil }
        let l = Self.tokenLabel(loaded), m = Self.tokenLabel(max)
        return "Loaded with \(l) of the \(m) this model supports. Chats compact as they approach \(l). "
            + "A larger load uses more memory — change it in Settings ▸ Endpoints."
    }

    /// Compact token count: 1048576 → "1M", 65536 → "65K", 512 → "512".
    static func tokenLabel(_ n: Int) -> String {
        if n >= 1_000_000 { return "\(n / 1_000_000)M" }
        return n >= 1_000 ? "\(n / 1_000)K" : "\(n)"
    }
    /// File size on disk in bytes. LM Studio's `/api/v0/models` reports this as `size_bytes`;
    /// some OpenAI-compatible backends (llama-swap, MLX) use `size`. Decode whichever is present
    /// and read through `fileSizeBytes`.
    let sizeBytes: Int?
    /// Legacy `size` field, used as a fallback when `size_bytes` is absent.
    let sizeBytesAlt: Int?
    /// File size preferring the canonical `size_bytes`, falling back to the legacy `size`.
    var fileSizeBytes: Int? { sizeBytes ?? sizeBytesAlt }
    /// When true, LM Studio will not evict this model from RAM when another is loaded.
    var keepInRam: Bool?

    /// Zero-cost to use. Only meaningful for OpenRouter models (set from the
    /// API's pricing data when mapped); local models default to false and the
    /// UI never shows the flag for them. Not part of the LM Studio wire format.
    var isFree: Bool = false

    /// Authoritative tool-use flag from a provider that reports it (OpenRouter's
    /// `supported_parameters`). When nil (LM Studio), fall back to the id heuristic.
    /// Not part of the LM Studio wire format.
    var toolUseSupported: Bool? = nil

    /// What the server itself says the model can do, when it says anything. nil means
    /// the server is silent and the capability getters fall back to id heuristics.
    var capabilities: DeclaredCapabilities? = nil

    /// What the model takes as input, per mlx-serve (`["text", "image"]`). Its
    /// `capabilities` list never names vision, so this is where vision is declared.
    var inputModalities: [String]? = nil

    /// USD per million tokens, from the provider's own model list (OpenRouter, Nous).
    /// nil when the provider doesn't publish a price — never estimated or borrowed.
    /// Not part of the LM Studio wire format.
    var inputPricePerM: Double? = nil
    var outputPricePerM: Double? = nil
    /// Last day of a free promo (the list's `expiration_date`, UTC midnight); only set
    /// on free models, since on paid ones that date means the model is retiring.
    var freeUntil: Date? = nil
    /// For a `:free` variant, the paid version's prices when the same list has it.
    var normalInputPricePerM: Double? = nil
    var normalOutputPricePerM: Double? = nil
    /// When the provider added the model to its list (OpenRouter's `created`). Drives the
    /// NEW badge; nil for providers that don't say. Not part of the LM Studio wire format.
    var createdAt: Date? = nil

    private enum CodingKeys: String, CodingKey {
        case id, object, type, arch, quantization, state, publisher
        case maxContextLength = "max_context_length"
        case loadedContextLength = "loaded_context_length"
        case sizeBytes = "size_bytes"
        case sizeBytesAlt = "size"
        case keepInRam = "keep_in_ram"
        case capabilities
        case inputModalities = "input_modalities"
    }

    // MARK: Derived

    var isEmbeddingModel: Bool {
        // A server-declared embedder (llama-swap `bge-m3-1024`) carries no "embed"
        // in its id, so the name heuristic below would miss it.
        if capabilities?.embeddings == true { return true }
        // When the v0 API provides a type, trust it exclusively — name heuristics
        // produce false positives (e.g. qwen3-embedding-4b-dwq has type "llm").
        if let type { return type.hasPrefix("embed") }
        if let obj = object, obj == "embedding" { return true }
        return id.lowercased().contains("embed")
    }

    var isLoaded: Bool { state == "loaded" }

    /// Authoritative when `type` is known; falls back to heuristic for /v1/models.
    var supportsVision: Bool {
        if let type { return type == "vlm" }
        if let inputModalities { return inputModalities.contains("image") }
        if let declared = capabilities?.vision { return declared }
        return Self.supportsVision(modelID: id)
    }

    /// Strip publisher prefix when present; LM Studio echoes `org/model` in `id`.
    var shortName: String {
        if let slash = id.firstIndex(of: "/") { return String(id[id.index(after: slash)...]) }
        return id
    }

    /// The provider / organization prefix in OpenRouter IDs (`org/model` format).
    /// Returns nil for LM Studio IDs that have no slash.
    ///
    /// OpenRouter's auto-updating aliases (`~anthropic/claude-sonnet-latest`) carry
    /// a leading `~`; it's stripped so they group with their real vendor instead of
    /// spawning a parallel `~anthropic` bucket. `id` keeps the `~` for requests.
    var providerID: String? {
        guard let slash = id.firstIndex(of: "/") else { return nil }
        return String(id[id.startIndex..<slash]).trimmingCharacters(in: ["~"])
    }

    /// Unified family grouping key for filter pills.
    /// OpenRouter models use the provider prefix (e.g. `"anthropic"`, `"openai"`);
    /// local LM Studio models fall back to architecture family (e.g. `"llama"`, `"qwen"`).
    var familyTag: String? {
        if let p = providerID { return p }
        return displayArch
    }

    /// Back-compat alias used elsewhere in the app (e.g. the model-switcher menu).
    var displayName: String { id }

    /// Human family name — strips size, quant, format, and role suffixes that are
    /// already surfaced in the metric strip. Falls back to `shortName` when filtering
    /// would leave nothing meaningful.
    /// Examples:
    ///   `mlx-community/Qwen2.5-VL-7B-Instruct-4bit` → `Qwen2.5-VL`
    ///   `lmstudio-community/Meta-Llama-3.1-8B-Instruct-GGUF` → `Meta-Llama-3.1`
    ///   `bartowski/gemma-3-27b-it-GGUF` → `gemma-3`
    ///   `phi-3-mini-4k-instruct-q4_k_m` → `phi-3-mini`
    var familyName: String {
        let tokens = shortName.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        let kept = tokens.filter { !Self.isVariantToken($0) }
        guard !kept.isEmpty else { return shortName }
        return kept.joined(separator: "-")
    }

    /// True for tokens that describe quant/format/size/role rather than identity.
    private static func isVariantToken(_ raw: String) -> Bool {
        let t = raw.lowercased()
        if t.isEmpty { return false }

        // Size: 7b, 7.5b, 70b, 1.5b, 350m
        if matchesNumericSuffix(t, suffix: "b") { return true }
        if matchesNumericSuffix(t, suffix: "m") { return true }
        // Bit width: 4bit, 8bit, 16bit
        if t.hasSuffix("bit"), Int(t.dropLast(3)) != nil { return true }
        // MoE size shorthand: 8x7b, 2x22b
        if t.contains("x"), t.hasSuffix("b") {
            let parts = t.dropLast().split(separator: "x")
            if parts.count == 2, parts.allSatisfy({ Double($0) != nil }) { return true }
        }
        // Active-parameters tag: a3b, a22b
        if t.hasPrefix("a"), matchesNumericSuffix(String(t.dropFirst()), suffix: "b") { return true }
        // Context shorthand: 4k, 128k, 1m
        if t.hasSuffix("k"), Double(t.dropLast()) != nil { return true }
        // Quantization labels — bare or with grouping suffixes
        let quantPrefixes = ["q", "iq", "fp", "bf"]
        for prefix in quantPrefixes where t.hasPrefix(prefix) {
            let rest = t.dropFirst(prefix.count)
            if let first = rest.first, first.isNumber { return true }
        }
        // Containers and quant systems
        let exact: Set<String> = [
            "gguf", "ggml", "mlx", "awq", "gptq", "exl2", "exl3", "safetensors",
            "instruct", "it", "chat", "base", "sft", "dpo", "rlhf",
            "tuned", "finetune", "finetuned", "uncensored",
            "preview", "experimental", "alpha", "beta", "rc",
        ]
        return exact.contains(t)
    }

    /// `"7b"`, `"1.5b"` → true; `"qwen2.5"` → false; `"b"` alone → false.
    private static func matchesNumericSuffix(_ token: String, suffix: Character) -> Bool {
        guard token.last == suffix, token.count > 1 else { return false }
        return Double(token.dropLast()) != nil
    }

    /// Best-effort parameter size, e.g. `"7B"`, `"70B"`. nil when not embedded in the id.
    /// Walks the id looking for `<number>B` not immediately followed by a letter.
    var parameterSize: String? {
        let chars = Array(id)
        var i = 0
        while i < chars.count {
            if chars[i].isNumber {
                var j = i
                while j < chars.count, chars[j].isNumber || chars[j] == "." { j += 1 }
                if j < chars.count, chars[j] == "b" || chars[j] == "B" {
                    let next = j + 1
                    if next >= chars.count || !chars[next].isLetter {
                        return String(chars[i..<j]) + "B"
                    }
                }
                i = j
            } else {
                i += 1
            }
        }
        return nil
    }

    /// Human-readable file size, e.g. `"4.2 GB"`, `"512 MB"`. nil when unknown.
    var fileSizeFormatted: String? {
        guard let bytes = fileSizeBytes, bytes > 0 else { return nil }
        let gb = Double(bytes) / 1_073_741_824
        if gb >= 1 {
            return String(format: gb >= 10 ? "%.0f GB" : "%.1f GB", gb)
        }
        let mb = Double(bytes) / 1_048_576
        return String(format: mb >= 100 ? "%.0f MB" : "%.1f MB", mb)
    }

    /// True for mixture-of-experts models (e.g. Mixtral 8x7B, Llama 4 Scout 17B-16E).
    /// MoE IDs embed the *active* parameter count, not total weight — estimating
    /// size from active params produces a number that's 4–8× too small.
    private var isMixtureOfExperts: Bool {
        let lower = id.lowercased()
        // Sparse-expert shorthand: "8x7b", "2x22b"
        if lower.range(of: #"\d+x\d+[bm]"#, options: .regularExpression) != nil { return true }
        // Expert-count suffix after a separator: "-16e-", "-16e" at end of segment
        if lower.range(of: #"[-_]\d+e(?:[-_]|$)"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// Best-effort human-readable size: exact API value when available, otherwise
    /// estimated from parameter count × quantization bit-depth (prefixed with `~`).
    /// Returns nil when neither source provides enough information, or when the model
    /// is a mixture-of-experts (active-param estimates are off by 4–8× for MoE).
    var displaySizeFormatted: String? {
        if let exact = fileSizeFormatted { return exact }

        // MoE models list active-parameter counts in their IDs, not total weight.
        // The estimation below would show e.g. ~8.7 GB for a model that actually
        // needs 70+ GB in RAM — suppress it rather than show a misleading number.
        if isMixtureOfExperts { return nil }
        // Parse parameter count from id (e.g. "30B" → 30 × 10⁹).
        guard let paramStr = parameterSize else { return nil }
        let upper = paramStr.uppercased()
        let scale: Double
        let digits: String
        if upper.hasSuffix("B") {
            scale = 1_000_000_000; digits = String(upper.dropLast())
        } else if upper.hasSuffix("M") {
            scale = 1_000_000; digits = String(upper.dropLast())
        } else { return nil }
        guard let paramCount = Double(digits), paramCount > 0 else { return nil }
        let params = paramCount * scale

        // Parse bit-depth from quantization. Handles "4bit", "Q4_K_M", "f16", etc.
        let q = (quantization ?? "").lowercased()
        let bits: Double
        if      q.contains("2bit") || q.hasPrefix("q2") || q == "int2" { bits = 2 }
        else if q.contains("3bit") || q.hasPrefix("q3")                { bits = 3 }
        else if q.contains("4bit") || q.hasPrefix("q4") || q == "int4" { bits = 4 }
        else if q.contains("5bit") || q.hasPrefix("q5")                { bits = 5 }
        else if q.contains("6bit") || q.hasPrefix("q6")                { bits = 6 }
        else if q.contains("8bit") || q.hasPrefix("q8") || q == "int8" { bits = 8 }
        else if q.contains("f16") || q == "float16" || q == "fp16"     { bits = 16 }
        else if q.contains("f32") || q == "float32" || q == "fp32"     { bits = 32 }
        else { return nil }

        // ~10% overhead for non-quantized layers, buffers, and metadata.
        let bytes = params * bits / 8.0 * 1.10
        let gb = bytes / 1_073_741_824
        if gb >= 10 { return "~\(Int(gb.rounded())) GB" }
        if gb >= 1  { return String(format: "~%.1f GB", gb) }
        let mb = bytes / 1_048_576
        return String(format: "~%.0f MB", mb)
    }

    /// Display arch — prefers API field, falls back to a rough id-derived guess.
    var displayArch: String? {
        if let arch { return arch }
        let lower = id.lowercased()
        for needle in ["qwen", "llama", "gemma", "mistral", "phi", "deepseek", "pixtral", "llava", "moondream"] {
            if lower.contains(needle) { return needle }
        }
        return nil
    }

    /// Heuristic thinking/reasoning detection — models that emit <think> blocks.
    var supportsThinking: Bool {
        let lower = id.lowercased()
        let needles = [
            "deepseek-r",       // r1, r1.5, r2
            "qwq",
            "qwen3",            // thinking mode enabled by default
            "skywork-o",
            "phi-4-reasoning",
            "granite-reasoning",
            "o1-",              // local o1 fine-tunes
            "-o1",
            "thinking",
            "reasoning",
        ]
        return needles.contains { lower.contains($0) }
    }

    /// Tool-use support. Authoritative when a provider reports it (`toolUseSupported`,
    /// e.g. OpenRouter) or the server declares capabilities (llama-swap, LM Studio).
    /// Otherwise we default to `true` — the OpenAI-compatible API accepts `tools`
    /// for any model — and only return `false` for embeddings and base/pretrained
    /// variants. `toolUseVerified` tells the UI which of those two it got.
    var supportsToolUse: Bool {
        if let toolUseSupported { return toolUseSupported }
        // A declaration that omits tools is a "no": bge-m3 declares only embeddings.
        if let capabilities, !capabilities.isEmpty { return capabilities.tools ?? false }

        let lower = id.lowercased()

        // Embedding models never support chat tools.
        if isEmbeddingModel { return false }

        // Base/pretrained variants are the clearest signal of no tool support.
        let baseIndicators = [
            "base", "pretrained", "raw-base", "foundation",
        ]
        if baseIndicators.contains(where: { lower.contains($0) }) { return false }

        return true
    }

    /// True when `supportsToolUse` came from the provider or server rather than the
    /// id heuristic, so the catalog can tell a declared "yes" from a guessed one.
    var toolUseVerified: Bool { toolUseSupported != nil || capabilities?.isEmpty == false }

    /// Heuristic vision detection — used when `type` is absent (/v1/models fallback).
    static func supportsVision(modelID: String) -> Bool {
        let id = modelID.lowercased()
        let needles = [
            "-vl",          // qwen-vl, qwen2.5-vl
            "vision",       // phi-3-vision, ovis-vision
            "llava",
            "gemma-3", "gemma3",
            "pixtral",
            "moondream",
            "internvl",
            "minicpm-v", "minicpm-o",
            "idefics",
            "molmo",
            "cogvlm",
            "bakllava",
            "llama-3.2-11b", "llama-3.2-90b",   // vision variants
            "mistral-small-3.1",
        ]
        return needles.contains { id.contains($0) }
    }
}

struct ModelsResponse: Decodable {
    let data: [LMStudioModel]

    private enum CodingKeys: String, CodingKey { case data }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var models = try c.decode([LMStudioModel].self, forKey: .data)
        // Same array again, reading only the context-size fields each backend names
        // its own way; best effort, so an odd shape never fails the model list.
        let contexts = (try? c.decode([ContextFields].self, forKey: .data)) ?? []
        for (i, ctx) in zip(models.indices, contexts) {
            models[i].maxContextLength = models[i].maxContextLength ?? ctx.resolved
        }
        data = models
    }
}

/// Context size as backends other than LM Studio report it in `/v1/models`.
struct ContextFields: Decodable {
    let context_length: Int?   // llama-swap, exo, Together, Fireworks
    let context_window: Int?   // Groq
    let max_model_len: Int?    // vLLM
    let meta: Meta?            // llama.cpp / llama-swap
    struct Meta: Decodable {
        let n_ctx: Int?        // context the server runs it at (llama-swap)
        let n_ctx_train: Int?  // the model's trained maximum (llama-server)
    }

    /// First reported size, preferring what the server runs over the trained maximum.
    var resolved: Int? { context_length ?? context_window ?? max_model_len ?? meta?.n_ctx ?? meta?.n_ctx_train }
}

/// A server's own capability declaration for one model. Two wire shapes exist:
/// llama-swap sends `{"function_calling": true, "vision": true, "embeddings": true}`,
/// LM Studio's `/api/v0` sends `["tool_use"]`. A key the server leaves out stays nil.
struct DeclaredCapabilities: Decodable, Hashable {
    var tools: Bool?
    var vision: Bool?
    var embeddings: Bool?

    init(tools: Bool? = nil, vision: Bool? = nil, embeddings: Bool? = nil) {
        self.tools = tools
        self.vision = vision
        self.embeddings = embeddings
    }

    /// Nothing recognisable was declared; treat the server as silent.
    var isEmpty: Bool { tools == nil && vision == nil && embeddings == nil }

    /// Never throws: an unrecognised shape decodes as an empty declaration rather
    /// than failing the whole model list over one optional field.
    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let flags = try? single.decode([String: Bool].self) {
            tools = flags["function_calling"]
            vision = flags["vision"]
            embeddings = flags["embeddings"]
        } else if let names = try? single.decode([String].self) {
            // The list names what the model has, so absence is a "no", not unknown.
            tools = names.contains("tool_use")
            vision = names.contains("vision")
            embeddings = names.contains("embeddings")
        }
    }
}
