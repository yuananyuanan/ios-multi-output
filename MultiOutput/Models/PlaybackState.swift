import Foundation

enum PlaybackState: Equatable {
    case stopped, playing, paused

    var title: String {
        switch self {
        case .stopped: "已停止"
        case .playing: "播放中"
        case .paused: "已暂停"
        }
    }
}

enum EngineStatus: Equatable {
    case idle, running, failed(String)

    var title: String {
        switch self {
        case .idle: "空闲"
        case .running: "运行中"
        case .failed: "失败"
        }
    }
}

enum AudioSource: Equatable {
    case file(URL, name: String)
    case signal(TestSignal)

    var title: String {
        switch self {
        case .file(_, let name): name
        case .signal(let signal): signal.title
        }
    }
}

nonisolated struct LevelReading: Sendable, Equatable {
    var left: Float
    var right: Float
    static let silent = LevelReading(left: 0, right: 0)
}

struct DiagnosticEvent: Identifiable, Equatable {
    enum Kind: String {
        case route = "路由"
        case interruption = "中断"
        case engine = "引擎"
        case error = "错误"
    }

    let id = UUID()
    let date: Date
    let kind: Kind
    let message: String
}

struct CompatibilityRecord: Identifiable, Codable, Equatable {
    enum Outcome: String, Codable {
        case works = "可用"
        case fails = "不可用"
        case restricted = "受 iOS 限制"

        static func from(engineStarted: Bool, requested: Int, heard: Int) -> Outcome {
            guard engineStarted, heard > 0 else { return engineStarted ? .fails : .restricted }
            return heard >= requested ? .works : .restricted
        }
    }

    var id = UUID()
    let date: Date
    let deviceModel: String
    let systemVersion: String
    let mode: String
    let outputs: [String]
    let heardOutputs: [String]
    let outcome: Outcome
}
