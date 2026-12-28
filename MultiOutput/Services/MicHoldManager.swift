import AVFoundation
import Foundation
import Observation

/// 实验功能「本机麦克风占位」。
///
/// 目的：在滴滴车主开始行程录音之前，先激活一个
/// 「输入 = iPhone 本机麦克风、输出 = 蓝牙媒体通道（A2DP）」的音频会话并保持运行，
/// 观察滴滴是否会继承这条路由，而不是打开蓝牙通话通道（HFP，车机显示「通话中」）。
///
/// 诚实说明：iOS 里每个 App 管自己的音频会话，第三方 App 无法锁死滴滴的路由。
/// 本功能只是抢先占位 + 路由变化时重新声明本机麦克风偏好，效果必须实车验证，
/// 不保证能压住滴滴。录音数据只在内存里丢弃，不保存、不上传。
@MainActor
@Observable
final class MicHoldManager {
    private(set) var isOn = false
    private(set) var isStarting = false
    private(set) var inputDescription = "未开启"
    private(set) var outputDescription = "未开启"
    private(set) var statusText = "未开启"
    private(set) var lastEvent = ""
    /// 上次开启走到的步骤（持久化）：闪退重开后界面显示，定位崩溃点。
    private(set) var lastStep: String = UserDefaults.standard.string(forKey: "micHoldLastStep") ?? "无记录"
    /// 输入是否为本机麦克风（占位是否守住的核心指标）。
    private(set) var inputIsBuiltInMic = false
    /// 输出是否走蓝牙通话通道（HFP）——为 true 说明车机大概率显示「通话中」。
    private(set) var outputIsHandsFree = false
    /// 输出是否为蓝牙媒体通道（A2DP）——绿色「守住」必须同时满足此项。
    private(set) var outputIsA2DP = false
    /// 累计守住秒数（输入本机麦克风且输出蓝牙媒体 A2DP 的时间，与绿色判定同口径；
    /// 扬声器/听筒不算守住、不累计）。
    private(set) var heldSeconds = 0
    /// 被抢次数（守住→没守住的跳变次数）。
    private(set) var stolenCount = 0
    /// 强力重申次数（被抢后重新声明类别/首选输入/激活会话）。
    private(set) var reassertCount = 0
    /// 最近一次被抢时刻（无则「暂无」）。
    private(set) var lastStolenText = "暂无"

    var heldText: String {
        if heldSeconds < 60 { return "\(heldSeconds)秒" }
        return "\(heldSeconds / 60)分\(heldSeconds % 60)秒"
    }
    /// 当前是否守住：输入本机麦克风且输出不是蓝牙通话 HFP（重申判定口径）。
    var isGuarded: Bool { inputIsBuiltInMic && !outputIsHandsFree }
    /// 完全守住：输入本机麦克风且输出蓝牙媒体 A2DP（绿色判定/累计秒数口径）。
    var isFullyGuarded: Bool { inputIsBuiltInMic && outputIsA2DP }

    @ObservationIgnored private let session = AVAudioSession.sharedInstance()
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored var onEvent: ((String) -> Void)?
    /// 占位被系统停掉（中断不恢复/媒体服务重置恢复失败）时回调，供上层恢复原会话。
    @ObservationIgnored var onStopped: (() -> Void)?
    /// 开关目标状态与串行队列：快速拨动时后到操作等前一个完成，且只执行最新目标。
    @ObservationIgnored private var desiredOn = false
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored private var isRestartingEngine = false
    @ObservationIgnored private var lastReassertAt: Date = .distantPast
    @ObservationIgnored private var lastOverrideSpeaker: Bool?
    /// 周期巡检：每 1 秒查路由，没守住才重申（v5 只靠路由通知+单次重申，
    /// 滴滴抢走后通知不再来就一直压不住，2026-12-28 实车实证）。
    @ObservationIgnored private var guardTask: Task<Void, Never>?
    @ObservationIgnored private var wasGuarded: Bool?
    @ObservationIgnored private var consecutiveReassertFailures = 0
    @ObservationIgnored private var isReasserting = false
    /// 系统中断（来电等）期间为 true：巡检/路由变化都跳过重申，不跟系统抢会话。
    @ObservationIgnored private var isInterrupted = false
    /// 本轮被抢已用的升级（停引擎停会话整套重启）次数，上限 3 次，守住后清零。
    @ObservationIgnored private var escalationCount = 0
    /// 重申后等下一轮巡检再判成败：激活后立刻读路由系统还没 settle，
    /// 立刻判会误判失败、失败计数涨太快。
    @ObservationIgnored private var pendingReassertJudgement = false
    /// 累计守住的精确秒数（时间差累计，不数 tick），heldSeconds 为其整数展示。
    @ObservationIgnored private var heldAccumulated: TimeInterval = 0
    @ObservationIgnored private var lastGuardTickAt: Date?

    /// 重申冷却：前几次 2 秒，连续失败后指数退避封顶 30 秒低频重申，
    /// 避免没守住就每约 2 秒整套重启、跟滴滴抢路由横跳。
    private var reassertCooldown: TimeInterval {
        guard consecutiveReassertFailures >= 3 else { return 2 }
        return min(30, pow(2, Double(consecutiveReassertFailures - 1)))
    }

    func setOn(_ on: Bool) async {
        desiredOn = on
        let previous = operationTask
        let task = Task { @MainActor in
            await previous?.value
            // 排队期间目标又变了：跳过过期操作，只执行最新目标。
            guard self.desiredOn == on else { return }
            if on { await self.start() } else { self.stop() }
        }
        operationTask = task
        await task.value
    }

    func start() async {
        guard !isOn, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        // 开启失败要能还原开启前的会话，先快照。
        let previous = MicHoldSessionSnapshot(session: session)
        do {
            step("1 请求麦克风权限")
            try await PermissionsManager.ensureMicrophone()
            step("2 权限通过，激活会话")
            try activateSession()
            step("3 会话已激活，启动引擎tap")
            try startEngine()
            step("4 引擎已启动，注册监听")
            startObserving()
            step("5 全部完成，占位运行中")
            isOn = true
            heldSeconds = 0
            stolenCount = 0
            reassertCount = 0
            lastStolenText = "暂无"
            consecutiveReassertFailures = 0
            escalationCount = 0
            pendingReassertJudgement = false
            isInterrupted = false
            heldAccumulated = 0
            lastGuardTickAt = nil
            refreshRouteDescriptions()
            updateStatusText()
            wasGuarded = isGuarded
            startGuardTimer()
            log("本机麦克风占位已开启：输入 \(inputDescription)，输出 \(outputDescription)")
        } catch {
            isOn = false
            teardownEngine()
            stopObserving()
            previous.restore(on: session)
            statusText = "开启失败：\(AudioErrorHandler.message(for: error))"
            log(statusText)
            refreshRouteDescriptions()
        }
    }

    func stop() {
        desiredOn = false
        guard isOn else { return }
        isOn = false
        isInterrupted = false
        pendingReassertJudgement = false
        lastGuardTickAt = nil
        stopGuardTimer()
        stopObserving()
        teardownEngine()
        lastOverrideSpeaker = nil
        try? session.overrideOutputAudioPort(.none)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        statusText = "未开启"
        inputDescription = "未开启"
        outputDescription = "未开启"
        inputIsBuiltInMic = false
        outputIsHandsFree = false
        outputIsA2DP = false
        log("本机麦克风占位已关闭")
    }

    // MARK: - 会话与引擎

    private func activateSession() throws {
        // 关键选项：
        // - .allowBluetoothA2DP：允许输出走蓝牙媒体通道（立体声）。
        // - 不加 .allowBluetoothHFP：不主动请求蓝牙通话通道，避免车机进入「通话中」。
        // - 不加 .defaultToSpeaker：否则可能把输出抢回本机扬声器，而不是车机蓝牙。
        // - .mixWithOthers：允许与音乐/导航等其他 App 声音共存，不打断它们。
        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.allowBluetoothA2DP, .mixWithOthers]
        )
        try preferBuiltInMic()
        step("2.1 setCategory完成，setActive")
        try session.setActive(true)
        step("2.2 setActive完成，设置输出端口")
        applyOutputOverride()
        // 激活后再声明一次：部分设备上激活会重置首选输入。
        try preferBuiltInMic()
    }

    /// playAndRecord 默认输出听筒：无蓝牙媒体/车机/耳机输出时强制扬声器，
    /// 有 A2DP 等外部输出时取消强制，让系统走外部通道。状态不变不重复调用防自激。
    private func applyOutputOverride() {
        let outputs = session.currentRoute.outputs
        // HFP 在场时绝不强制扬声器：扬声器覆盖会和「回 A2DP」打架，
        // 只清掉旧覆盖（.none），让系统按类别重新选输出。
        if outputs.contains(where: { $0.portType == .bluetoothHFP }) {
            guard lastOverrideSpeaker != false else { return }
            lastOverrideSpeaker = false
            try? session.overrideOutputAudioPort(.none)
            log("输出在蓝牙通话 HFP，已清扬声器覆盖，等系统回媒体通道")
            return
        }
        let external: [AVAudioSession.Port] = [.bluetoothA2DP, .carAudio, .headphones, .usbAudio, .airPlay, .lineOut, .HDMI]
        let hasExternal = outputs.contains { external.contains($0.portType) }
        let wantSpeaker = !hasExternal
        guard lastOverrideSpeaker != wantSpeaker else { return }
        lastOverrideSpeaker = wantSpeaker
        try? session.overrideOutputAudioPort(wantSpeaker ? .speaker : .none)
        log(wantSpeaker ? "无蓝牙媒体输出，输出切本机扬声器" : "检测到外部输出，取消扬声器强制")
    }

    private func preferBuiltInMic() throws {
        guard let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else {
            throw AppAudioError.builtInMicUnavailable
        }
        try session.setPreferredInput(builtIn)
    }

    private func startEngine() throws {
        teardownEngine()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // 防闪退：格式无效（采样率 0/无声道）时 installTap/connect 会抛
        // NSException 直接 abort，Swift catch 接不住。先校验再动手。
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AppAudioError.builtInMicUnavailable
        }
        input.removeTap(onBus: 0)
        // 监听输入只为保持会话活跃；采样直接丢弃，不保存。
        step("3.1 格式校验通过 \(format.sampleRate)Hz \(format.channelCount)声道，installTap")
        // tap 回调在实时音频队列执行：闭包绝不能继承 @MainActor 隔离，
        // 否则 iOS 27 隔离检查直接 SIGTRAP 闪退（v2-v4 根因，崩溃日志实证）。
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.discardTap())
        // 不连混音器：单声道输入连立体声混音器是 NSException abort 高危点，
        // Swift catch 接不住。只 tap 保持会话活跃，采样丢弃，无啸叫风险。
        step("3.2 tap已装，engine.start")
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    /// nonisolated 工厂：返回的 tap 闭包不带任何隔离、不捕获状态，采样直接丢弃。
    nonisolated private static func discardTap() -> AVAudioNodeTapBlock {
        { _, _ in }
    }

    private func teardownEngine() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    // MARK: - 路由变化与中断

    private func startObserving() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Task { @MainActor in self?.handleRouteChange(reason: reason) }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let shouldResume = ((note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0)
                & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0
            Task { @MainActor in self?.handleInterruption(type: type, shouldResume: shouldResume) }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleMediaServicesReset() }
        })
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] note in
            // 只处理自己引擎的配置变化，播放引擎的变化不触发占位重启。
            guard let changed = note.object as? AVAudioEngine else { return }
            Task { @MainActor in
                guard let self, changed === self.engine else { return }
                self.handleEngineConfigurationChange()
            }
        })
    }

    private func stopObserving() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    private func handleRouteChange(reason: AVAudioSession.RouteChangeReason?) {
        guard isOn, !isReasserting else { return }
        refreshRouteDescriptions()
        noteGuardTransition()
        updateStatusText()
        // 中断期间不抢会话，等中断结束再重申。
        guard !isInterrupted else { return }
        log("路由变化（\(Self.reasonLabel(reason))）：输入 \(inputDescription)，输出 \(outputDescription)")
        if !isGuarded { strongReassert(reason: "路由变化") }
    }

    nonisolated static func reasonLabel(_ reason: AVAudioSession.RouteChangeReason?) -> String {
        switch reason {
        case .newDeviceAvailable: "新设备可用"
        case .oldDeviceUnavailable: "旧设备消失"
        case .categoryChange: "类别变化"
        case .override: "输出被覆盖"
        case .wakeFromSleep: "唤醒"
        case .noSuitableRouteForCategory: "无合适路由"
        case .routeConfigurationChange: "路由配置变化"
        default: "未知原因"
        }
    }

    // MARK: - 强力重申与周期巡检（v6）

    /// 被抢后的强力重申。v5 只 setPreferredInput 一次：首选输入只管我方会话的
    /// 输入偏好，滴滴会话把系统路由切到 HFP 后，单声明偏好抢不回来
    /// （2026-12-28 实车：刚开始压住、后面压不住）。
    /// v6 整套重申：重设类别（明确不带 .allowBluetoothHFP）→ 首选本机麦克风 →
    /// 重新激活会话 → 清输出覆盖 → 再声明首选输入；连续 3 次仍没守住则升级
    /// 为停引擎+停用会话再整套激活（每轮被抢最多升级 3 次，之后指数退避
    /// 到 30 秒低频重申，不无限整套重启），逼系统重算路由。
    /// mode 保持 .default：.voiceChat 会招 HFP 禁用；.measurement 只关信号处理、
    /// 对路由无文档保证且可能影响输出选择，不引入新变量。
    private func strongReassert(reason: String) {
        guard isOn, !isReasserting, !isInterrupted, !pendingReassertJudgement else { return }
        // 冷却随连续失败指数退避（2 秒起、封顶 30 秒）：重申本身触发路由
        // 变化通知，无冷却会自激；没守住时低频重申，不跟滴滴横跳抢路由。
        guard Date().timeIntervalSince(lastReassertAt) > reassertCooldown else { return }
        isReasserting = true
        defer { isReasserting = false }
        lastReassertAt = Date()
        reassertCount += 1
        // 升级（停引擎+停会话整套重启）每轮被抢最多 3 次，之后只做普通重申。
        let escalate = consecutiveReassertFailures >= 3 && escalationCount < 3
        if escalate { escalationCount += 1 }
        do {
            if escalate {
                teardownEngine()
                try? session.setActive(false)
            }
            try activateSession()
            if engine?.isRunning != true { try startEngine() }
            refreshRouteDescriptions()
            noteGuardTransition()
            // 成败等下一轮巡检确认（路由 settle 后再读），这里不立刻判失败。
            pendingReassertJudgement = true
            updateStatusText()
            log("\(reason)：第\(reassertCount)次\(escalate ? "升级" : "")重申已发出，等巡检确认，输入 \(inputDescription)，输出 \(outputDescription)")
        } catch {
            consecutiveReassertFailures += 1
            updateStatusText()
            logFailure("\(reason)：第\(reassertCount)次重申失败（连续\(consecutiveReassertFailures)次）：\(AudioErrorHandler.message(for: error))")
            if escalate {
                // 升级时引擎已拆、会话已停，激活再抛错不能留 isOn=true 的空壳：
                // 先整套恢复一次，恢复不了就如实停占位。
                do {
                    try activateSession()
                    if engine?.isRunning != true { try startEngine() }
                    refreshRouteDescriptions()
                    pendingReassertJudgement = true
                    updateStatusText()
                    log("升级重申失败后已恢复会话与引擎，等巡检确认")
                } catch {
                    markStopped(status: "升级重申失败且恢复不了，占位已停止：\(AudioErrorHandler.message(for: error))")
                }
            }
        }
    }

    /// 状态文字与真实守住状态绑定，没守住就写明正在重申及连续失败次数，不说谎。
    private func updateStatusText() {
        guard isOn else { return }
        let newText: String
        if isInterrupted {
            newText = "被系统中断（来电等），等中断结束"
        } else if isGuarded {
            newText = "占位运行中"
        } else if consecutiveReassertFailures > 0 {
            newText = reassertCooldown >= 30
                ? "没守住，低频重申中（连续失败\(consecutiveReassertFailures)次）"
                : "没守住，正在重申（连续失败\(consecutiveReassertFailures)次）"
        } else {
            newText = "没守住，正在重申"
        }
        if statusText != newText { statusText = newText }
    }

    /// 失败日志降频：首次、升级时、每 5 次才进日志，防止刷满 200 条把有用记录挤掉。
    private func logFailure(_ message: String) {
        if consecutiveReassertFailures <= 1 || consecutiveReassertFailures % 5 == 0 {
            log(message)
        } else if lastEvent != message {
            lastEvent = message
        }
    }

    private func startGuardTimer() {
        stopGuardTimer()
        guardTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isOn else { return }
                self.guardTick()
            }
        }
    }

    private func stopGuardTimer() {
        guardTask?.cancel()
        guardTask = nil
    }

    private func guardTick() {
        let now = Date()
        let elapsed = lastGuardTickAt.map { now.timeIntervalSince($0) } ?? 0
        lastGuardTickAt = now
        refreshRouteDescriptions()
        noteGuardTransition()
        // 中断期间跳过巡检重申与失败判定，不抢会话、不累计失败。
        guard !isInterrupted else { updateStatusText(); return }
        // 上一轮重申的成败在此确认（路由已 settle）。
        if pendingReassertJudgement {
            pendingReassertJudgement = false
            if isGuarded {
                consecutiveReassertFailures = 0
                escalationCount = 0
                log("重申后巡检确认守住，输入 \(inputDescription)，输出 \(outputDescription)")
            } else {
                consecutiveReassertFailures += 1
                logFailure("重申后巡检仍没守住（连续\(consecutiveReassertFailures)次），输入 \(inputDescription)，输出 \(outputDescription)")
            }
        }
        if isFullyGuarded {
            // 只在 A2DP 完全守住时累计（与绿色判定同口径），用时间差不用 tick 数。
            heldAccumulated += min(elapsed, 2)
            let whole = Int(heldAccumulated)
            if heldSeconds != whole { heldSeconds = whole }
        }
        if isGuarded {
            consecutiveReassertFailures = 0
            escalationCount = 0
        }
        updateStatusText()
        if !isGuarded {
            strongReassert(reason: "周期巡检")
        }
    }

    /// 守住→没守住跳变计数（被抢次数/最近被抢时间），供界面一截图看清。
    private func noteGuardTransition() {
        let guarded = isGuarded
        if wasGuarded == true, !guarded {
            stolenCount += 1
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm:ss"
            lastStolenText = fmt.string(from: Date())
        }
        wasGuarded = guarded
    }

    private func handleInterruption(type: AVAudioSession.InterruptionType?, shouldResume: Bool) {
        guard isOn else { return }
        switch type {
        case .began:
            isInterrupted = true
            pendingReassertJudgement = false
            updateStatusText()
            log("占位会话被中断，中断期间暂停重申")
        case .ended:
            // 不管系统建不建议恢复都先整套重申：滴滴抢占可能以中断形式出现，
            // v5 在 shouldResume=false 时直接停占位，等于投降。重申失败才如实停。
            isInterrupted = false
            lastReassertAt = .distantPast
            do {
                try activateSession()
                if engine?.isRunning != true { try startEngine() }
                refreshRouteDescriptions()
                noteGuardTransition()
                // 状态按真实路由写：没守住不许无条件报「占位运行中」。
                updateStatusText()
                log("中断结束，已恢复占位（系统建议恢复：\(shouldResume ? "是" : "否")），输入 \(inputDescription)，输出 \(outputDescription)")
                if !isGuarded { strongReassert(reason: "中断结束") }
            } catch {
                markStopped(status: "中断后恢复失败，占位已停止：\(AudioErrorHandler.message(for: error))")
            }
        default:
            break
        }
    }

    private func handleMediaServicesReset() {
        guard isOn, !isInterrupted else { return }
        log("iOS 重置了媒体服务，正在重启占位")
        restartEngineAndSession(reason: "媒体服务重置")
    }

    private func handleEngineConfigurationChange() {
        guard isOn, !isRestartingEngine, !isInterrupted else { return }
        if engine?.isRunning == true {
            refreshRouteDescriptions()
            noteGuardTransition()
            log("音频硬件配置变化，占位引擎仍在运行：输入 \(inputDescription)，输出 \(outputDescription)")
            // 实车截图正是这条路：硬件配置变化后重启仍是 HFP。
            // 引擎在跑不等于守住，没守住就整套重申。
            if !isGuarded { strongReassert(reason: "硬件配置变化") }
        } else {
            log("音频硬件配置变化且占位引擎已停，正在重启")
            restartEngineAndSession(reason: "硬件配置变化")
        }
    }

    private func restartEngineAndSession(reason: String) {
        guard !isRestartingEngine else { return }
        isRestartingEngine = true
        defer { isRestartingEngine = false }
        do {
            teardownEngine()
            try activateSession()
            step("3 会话已激活，启动引擎tap")
            try startEngine()
            step("4 引擎已启动，注册监听")
            refreshRouteDescriptions()
            noteGuardTransition()
            updateStatusText()
            log("\(reason)后已重启占位：输入 \(inputDescription)，输出 \(outputDescription)")
        } catch {
            markStopped(status: "\(reason)后重启失败，占位已停止：\(AudioErrorHandler.message(for: error))")
        }
    }

    /// 被系统停掉时的统一收尾：状态、开关、回调都如实反映「已停止」。
    private func markStopped(status: String) {
        isOn = false
        desiredOn = false
        isInterrupted = false
        pendingReassertJudgement = false
        lastGuardTickAt = nil
        stopGuardTimer()
        stopObserving()
        teardownEngine()
        statusText = status
        refreshRouteDescriptions()
        log(status)
        onStopped?()
    }

    // MARK: - 路由展示

    func refreshRouteDescriptions() {
        let route = session.currentRoute
        // 值没变不赋值，避免巡检每秒触发界面重绘。
        let builtIn = route.inputs.contains { $0.portType == .builtInMic }
        if inputIsBuiltInMic != builtIn { inputIsBuiltInMic = builtIn }
        let handsFree = route.outputs.contains { $0.portType == .bluetoothHFP }
        if outputIsHandsFree != handsFree { outputIsHandsFree = handsFree }
        let a2dp = route.outputs.contains { $0.portType == .bluetoothA2DP }
        if outputIsA2DP != a2dp { outputIsA2DP = a2dp }
        let input = route.inputs.isEmpty
            ? "无输入"
            : route.inputs.map { "\(Self.portLabel($0.portType))（\($0.portName)）" }.joined(separator: " + ")
        if inputDescription != input { inputDescription = input }
        let output = route.outputs.isEmpty
            ? "无输出"
            : route.outputs.map { "\(Self.portLabel($0.portType))（\($0.portName)）" }.joined(separator: " + ")
        if outputDescription != output { outputDescription = output }
    }

    private func step(_ name: String) {
        lastStep = name
        UserDefaults.standard.set(name, forKey: "micHoldLastStep")
        UserDefaults.standard.synchronize()
    }

    private func log(_ message: String) {
        lastEvent = message
        onEvent?(message)
    }

    nonisolated static func portLabel(_ type: AVAudioSession.Port) -> String {
        switch type {
        case .builtInMic: "本机麦克风"
        case .builtInSpeaker: "本机扬声器"
        case .builtInReceiver: "听筒"
        case .bluetoothA2DP: "蓝牙媒体 A2DP"
        case .bluetoothHFP: "蓝牙通话 HFP"
        case .bluetoothLE: "蓝牙 LE"
        case .carAudio: "CarPlay 车机"
        case .headphones: "有线耳机"
        case .headsetMic: "耳机麦克风"
        case .usbAudio: "USB 音频"
        case .airPlay: "AirPlay"
        case .lineOut: "线路输出"
        case .lineIn: "线路输入"
        case .HDMI: "HDMI"
        case .displayPort: "DisplayPort"
        case .continuityMicrophone: "连续互通麦克风"
        default: "其他"
        }
    }
}


/// 开启占位前的会话快照，开启失败时还原，避免把原播放会话弄坏。
private struct MicHoldSessionSnapshot {
    let category: AVAudioSession.Category
    let mode: AVAudioSession.Mode
    let options: AVAudioSession.CategoryOptions
    let preferredInput: AVAudioSessionPortDescription?

    init(session: AVAudioSession) {
        category = session.category
        mode = session.mode
        options = session.categoryOptions
        preferredInput = session.preferredInput
    }

    func restore(on session: AVAudioSession) {
        try? session.setCategory(category, mode: mode, options: options)
        try? session.setPreferredInput(preferredInput)
        try? session.setActive(true)
    }
}
