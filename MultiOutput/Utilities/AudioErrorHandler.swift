import Foundation

enum AppAudioError: LocalizedError, Equatable {
    case noOutput
    case modeUnavailable(String)
    case channelMapRejected(Int32)
    case outputUnitUnavailable
    case signalUnavailable
    case microphoneDenied
    case noClickDetected

    var errorDescription: String? {
        switch self {
        case .noOutput: "没有可用的音频输出。"
        case .modeUnavailable(let mode): "\(mode)在此 iOS 版本上不可用。"
        case .channelMapRejected(let status): "iOS rejected the output routing (\(AudioErrorHandler.statusText(status)))."
        case .outputUnitUnavailable: "音频引擎的输出单元不可用。"
        case .signalUnavailable: "无法创建测试信号。"
        case .microphoneDenied: "麦克风权限未开启。请到系统设置里打开后再试。"
        case .noClickDetected: "麦克风没听到测试咔哒声，调高音量再试。"
        }
    }
}

enum AudioErrorHandler {
    static func message(for error: Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        let error = error as NSError
        return error.domain == NSOSStatusErrorDomain
            ? "Audio error \(statusText(Int32(error.code)))"
            : error.localizedDescription
    }

    /// Core Audio statuses are usually four printable characters.
    nonisolated static func statusText(_ status: Int32) -> String {
        let bytes = withUnsafeBytes(of: status.bigEndian, Array.init)
        guard bytes.allSatisfy({ (32...126).contains($0) }) else { return String(status) }
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }
}
