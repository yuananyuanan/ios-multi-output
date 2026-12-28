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
        micHold.onStopped = { [weak self] in
            guard let self else { return }
            micHoldTarget = false
            applySession()
            devices.refresh()
        }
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
    /// 开关目标状态 + 串行队列，快速拨动不竞态。
    private(set) var micHoldTarget = false
    @ObservationIgnored private var micHoldTask: Task<Void, Never>?

    func setMicHold(_ on: Bool) {
        micHoldTarget = on
        let previous = micHoldTask
        micHoldTask = Task { @MainActor in
            await previous?.value
            guard self.micHoldTarget == on else { return }
            if on { self.engine.stop() }
            await self.micHold.setOn(on)
            // 完成时目标已变则不做收尾，等最新操作处理。
            guard self.micHoldTarget == on else { return }
            if !on { self.applySession() }
            self.devices.refresh()
        }
    }

    /// 切换占位模式（与开关共用串行队列，切换即重启占位会话）。
    func setMicHoldMode(_ mode: MicHoldMode) {
        let previous = micHoldTask
        micHoldTask = Task { @MainActor in
            await previous?.value
            if self.micHold.isOn { self.engine.stop() }
            await self.micHold.setMode(mode)
            if !self.micHold.isOn { self.applySession() }
            self.devices.refresh()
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
