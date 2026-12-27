import Foundation

enum RoutingMode: String, Codable, CaseIterable, Identifiable {
    case systemRoute, multiRoute, dualRoute

    var id: String { rawValue }

    var title: String {
        switch self {
        case .systemRoute: "系统路由"
        case .multiRoute: "多路模式"
        case .dualRoute: "双路模式"
        }
    }

    var detail: String {
        switch self {
        case .systemRoute: "由 iOS 选一个输出，支持扬声器、蓝牙和 AirPlay。"
        case .multiRoute: "同时驱动符合条件的有线输出：USB、线路输出、耳机和 HDMI。"
        case .dualRoute: "本机扬声器加一个带麦耳机，蓝牙走通话音质。需要 iOS 26.2。"
        }
    }

    var usesChannelMap: Bool { self != .systemRoute }

    var isSupportedOnThisOS: Bool {
        guard self == .dualRoute else { return true }
        if #available(iOS 26.2, *) { return true }
        return false
    }
}

/// Whether a port type may join a mode, taken from the rules in AVAudioSessionTypes.h (iOS 26.5 SDK).
enum OutputEligibility: Equatable {
    case eligible
    case eligibleOnlyWhenAlone
    case notEligible

    static func of(_ kind: AudioDeviceKind, in mode: RoutingMode) -> OutputEligibility {
        switch mode {
        case .systemRoute:
            return .eligibleOnlyWhenAlone
        case .multiRoute:
            switch kind {
            case .usb, .lineOut, .headphones, .hdmi: return .eligible
            case .builtInSpeaker: return .eligibleOnlyWhenAlone
            default: return .notEligible
            }
        case .dualRoute:
            switch kind {
            case .builtInSpeaker, .headphones, .bluetoothLE, .bluetoothHFP: return .eligible
            default: return .notEligible
            }
        }
    }

    var label: String {
        switch self {
        case .eligible: "可组合"
        case .eligibleOnlyWhenAlone: "只能单独输出"
        case .notEligible: "此模式下不能组合"
        }
    }
}

struct AudioRoute: Equatable {
    var outputs: [AudioDevice] = []
    var inputs: [AudioDevice] = []

    var outputChannelCount: Int { outputs.reduce(0) { $0 + $1.channels.count } }
    var summary: String { outputs.isEmpty ? "无当前输出" : outputs.map(\.name).joined(separator: " + ") }
}

struct SessionSnapshot: Equatable {
    var category = "–"
    var mode = "–"
    var sampleRate = 0.0
    var preferredSampleRate = 0.0
    var ioBufferDuration = 0.0
    var preferredIOBufferDuration = 0.0
    var outputLatency = 0.0
    var inputLatency = 0.0
    var outputChannels = 0
    var maximumOutputChannels = 0
    var systemOutputVolume: Float = 0
    var isOtherAudioPlaying = false
}

/// A pairing from Apple's documentation. `tested` stays nil until a device run is recorded.
struct RouteCombination: Identifiable {
    enum Support: String {
        case documented = "文档标注支持"
        case restricted = "受 iOS 限制"
        case notDocumented = "未见文档说明"
    }

    var id: String { name }
    let name: String
    let mode: String
    let support: Support
    let note: String

    static let reference: [RouteCombination] = [
        .init(name: "USB + 有线耳机", mode: "多路模式", support: .documented, note: "苹果官方给出的该类别示例。"),
        .init(name: "USB + HDMI", mode: "多路模式", support: .documented, note: "两者都在符合条件的输出列表里。"),
        .init(name: "线路输出 + 耳机", mode: "多路模式", support: .documented, note: "两者都在符合条件的输出列表里。"),
        .init(name: "扬声器 + 有线输出", mode: "多路模式", support: .restricted, note: "只有没有其他符合条件的输出时才用扬声器。"),
        .init(name: "扬声器 + 有线耳机", mode: "双路模式", support: .documented, note: "iOS 26.2 及以上，扬声器为主路由。"),
        .init(name: "扬声器 + 蓝牙耳机", mode: "双路模式", support: .documented, note: "iOS 26.2 及以上，仅免提或 LE 音频。"),
        .init(name: "蓝牙 A2DP + 其他", mode: "多路模式", support: .restricted, note: "此类别下无法开启 A2DP 选项。"),
        .init(name: "AirPlay + 本地输出", mode: "多路模式", support: .notDocumented, note: "AirPlay 不在符合条件的输出列表里。"),
    ]
}
