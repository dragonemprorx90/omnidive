// Modified by the OmniDive project (2026) from DanielOu1208/stardive.
import ActionModels
import Foundation
import SonioxSpeech

extension ActionPreset {
    var title: String {
        switch self {
        case .deepSeek: "DeepSeek V4.1 Flash"
        case .terra: "GPT-6.1 Terra"
        case .gemini: "Gemini 3.5 Flash"
        case .opus: "Claude Opus 5.5"
        }
    }
}

extension OpenRouterRouting {
    var title: String {
        switch self {
        case .recommended: "Recommended"
        case .ultrafast: "Ultra Fast"
        case .latency: "Fastest response"
        case .throughput: "Fastest generation"
        case .price: "Cheapest"
        }
    }
}

extension ClaudeModel {
    /// Catalog ids are "author/model"; OpenRouter's own Claude ids start with "anthropic/".
    var catalogID: String { "claude/" + rawValue }

    init?(catalogID: String) {
        guard catalogID.hasPrefix("claude/") else { return nil }
        self.init(rawValue: String(catalogID.dropFirst("claude/".count)))
    }
}

enum ActionChoice: Equatable, RawRepresentable {
    case automatic
    /// The live call to ChatGPT, which hears and sees by itself.
    case live
    case model(String)

    /// The model to call with the user's own Claude key, or nil for OpenRouter.
    var claude: ClaudeModel? { ClaudeModel(catalogID: primaryID) }

    var primaryID: String {
        self == .automatic ? ActionPreset.deepSeek.rawValue : rawValue
    }

    init?(rawValue: String) {
        switch rawValue {
        case "automatic": self = .automatic
        case "live": self = .live
        case "deepSeek": self = .model(ActionPreset.deepSeek.rawValue)
        case "terra": self = .model(ActionPreset.terra.rawValue)
        case "gemini": self = .model(ActionPreset.gemini.rawValue)
        case "opus": self = .model(ActionPreset.opus.rawValue)
        default:
            guard rawValue.contains("/") else { return nil }
            self = .model(rawValue)
        }
    }

    var rawValue: String {
        switch self {
        case .automatic: "automatic"
        case .live: "live"
        case .model(let id): id
        }
    }
}

enum VoiceChoice: Hashable, RawRepresentable {
    case automatic, soniox, apple, server
    case openRouter(OpenRouterSpeechRecognizer.Model)

    init?(rawValue: String) {
        switch rawValue {
        case "automatic": self = .automatic
        case "soniox": self = .soniox
        case "apple": self = .apple
        case "server": self = .server
        default:
            guard let model = OpenRouterSpeechRecognizer.Model(rawValue: rawValue) else { return nil }
            self = .openRouter(model)
        }
    }

    var rawValue: String {
        switch self {
        case .automatic: "automatic"
        case .soniox: "soniox"
        case .apple: "apple"
        case .server: "server"
        case .openRouter(let model): model.rawValue
        }
    }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .soniox: "Soniox Realtime"
        case .apple: "Apple Speech"
        case .server: "My server"
        case .openRouter(.scribeLive): "Scribe v3 Live"
        case .openRouter(.scribeRealtime): "Scribe v2 Realtime"
        case .openRouter(.whisperTurbo): "Whisper v3 Turbo"
        case .openRouter(.transcribeMini): "GPT-4o Mini Transcribe"
        case .openRouter(.nova): "Nova-3"
        case .openRouter(.scribe): "Scribe v2"
        }
    }
}
