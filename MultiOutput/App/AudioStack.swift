import Foundation
import Observation

/// Owns the audio services and connects their events. View models read from this.
@Observable
final class AudioStack {
    let session = AudioSessionManager()
    let devices: AudioDeviceManager
    let engine = AudioEngineManager()
    let routing = AudioRoutingManager()
    let monitor = AudioMonitoringService()
    let micHold = MicHoldManager()
    let log = CompatibilityLog()

    var source: AudioSource?
    var errorMessage: String?
    var configuration = AudioConfiguration.load() {
        didSet { configuration.save() }
    }

    var signalParameters: SignalParameters {
        SignalParameters(
            frequency: configuration.toneFrequency,
            level: configuration.toneLevel,
            duration: configuration.signalDuration
        )
    }

    init() {
        devices = AudioDeviceManager(session: session)
        engine.onLevels = { [monitor] in monitor.ingest($0) }
        engine.onFinished = { [monitor] in monitor.log(.engine, "播放完成") }
        engine.onConfigurationChange = { [weak self] in self?.handleEngineConfigurationChange() }

        session.onRouteChange = { [weak self] reason in self?.handleRouteChange(reason) }
        session.onInterruption = { [weak self] message, began in
            guard let self else { return }
            monitor.log(.interruption, message)
            // shortcut: playback stops instead of resuming from the same position, add resume if interrupted sessions matter.
            if began { engine.stop() }
        }
        micHold.onEvent = { [weak self] message in self?.monitor.log(.route, message) }
        session.onMediaServicesReset = { [weak self] in
            guard let self else { return }
            monitor.log(.error, "iOS 重置了媒体服务")
            engine.stop()
            applySession()
        }
    }

    func start() {
        session.startObserving()
        applySession()
    }

    /// 开关「本机麦克风占位」：开启时停掉本 App 播放并让占位会话接管；
    /// 关闭后恢复原来的路由模式会话。
    func setMicHold(_ on: Bool) {
        Task { @MainActor in
            if on { engine.stop() }
            await micHold.setOn(on)
            if !on { applySession() }
            devices.refresh()
        }
    }

    func applySession() {
        // 占位运行期间不要用播放类会话覆盖它。
        guard !micHold.isOn else { devices.refresh(); return }
        do {
            try session.apply(mode: routing.mode, configuration: configuration)
            monitor.log(.engine, "会话已设为\(routing.mode.title)")
        } catch {
            report(error)
        }
        devices.refresh()
    }

    func setMode(_ mode: RoutingMode) {
        guard mode != routing.mode else { return }
        engine.stop()
        routing.mode = mode
        applySession()
    }

    func report(_ error: Error) {
        let message = AudioErrorHandler.message(for: error)
        errorMessage = message
        monitor.log(.error, message)
    }

    private func handleRouteChange(_ reason: String) {
        if micHold.isOn { micHold.refreshRouteDescriptions() }
        let outputsChanged = devices.refresh()
        monitor.log(.route, "\(reason): \(devices.route.summary)")
        // Channel positions depend on the exact port order, so a changed route invalidates the running map.
        if outputsChanged, engine.playback != .stopped {
            engine.stop()
            monitor.log(.engine, "因输出变化已停止")
        }
    }

    private func handleEngineConfigurationChange() {
        monitor.log(.engine, "音频硬件配置已变化")
        session.refreshSnapshot()
        if engine.playback != .stopped { engine.stop() }
    }
}
