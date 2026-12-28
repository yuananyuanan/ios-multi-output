import SwiftUI

struct DashboardView: View {
    let model: DashboardViewModel
    let playback: PlaybackViewModel

    var body: some View {
        Screen(title: "多路输出") {
            Card(title: "本机麦克风占位（实验）", symbol: "mic.fill", tint: Theme.peach) {
                Toggle("开启占位", isOn: Binding(
                    get: { model.stack.micHold.isOn || model.stack.micHold.isStarting },
                    set: { model.stack.setMicHold($0) }
                ))
                .font(.headline)
                Picker("占位模式", selection: Binding(
                    get: { model.stack.micHold.mode },
                    set: { model.stack.setMicHoldMode($0) }
                )) {
                    ForEach(MicHoldMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text(model.stack.micHold.mode.detail)
                    .font(.footnote).foregroundStyle(.secondary)
                MetricRow(label: "状态", value: model.stack.micHold.statusText)
                MetricRow(label: "当前输入", value: model.stack.micHold.inputDescription)
                MetricRow(label: "当前输出", value: model.stack.micHold.outputDescription)
                MetricRow(label: "上次步骤", value: model.stack.micHold.lastStep)
                if model.stack.micHold.isOn || model.stack.micHold.reassertCount > 0 {
                    MetricRow(label: "累计守住（A2DP）", value: model.stack.micHold.heldText)
                    MetricRow(label: "被抢次数", value: "\(model.stack.micHold.stolenCount) 次")
                    MetricRow(label: "重申次数", value: "\(model.stack.micHold.reassertCount) 次")
                    MetricRow(label: "最近被抢", value: model.stack.micHold.lastStolenText)
                }
                // 每档计数分开显示，实车逐档对比（当前档带●）。
                ForEach(MicHoldMode.allCases) { mode in
                    let stats = model.stack.micHold.stats(for: mode)
                    MetricRow(
                        label: "\(mode == model.stack.micHold.mode ? "●" : "○") \(mode.title)档",
                        value: "守住\(Int(stats.heldSeconds) / 60)分\(Int(stats.heldSeconds) % 60)秒 · 被抢\(stats.stolenCount) · 重申\(stats.reassertCount)"
                    )
                }
                Button("清零各档计数") { model.stack.micHold.resetStats() }
                    .font(.footnote)
                if !model.stack.micHold.lastEvent.isEmpty {
                    MetricRow(label: "最近事件", value: model.stack.micHold.lastEvent)
                }
                if model.stack.micHold.isOn {
                    if model.stack.micHold.outputIsHandsFree {
                        Text("⚠️ 输出已走蓝牙通话通道（HFP），车机大概率显示「通话中」，占位没守住。")
                            .font(.footnote).foregroundStyle(.red)
                    } else if model.stack.micHold.inputIsBuiltInMic && model.stack.micHold.outputIsA2DP {
                        Text("✅ 输入在本机麦克风，输出走蓝牙媒体 A2DP。开滴滴导航后盯住这两行和车机显示。")
                            .font(.footnote).foregroundStyle(Theme.mint)
                    } else if model.stack.micHold.inputIsBuiltInMic {
                        Text("输入在本机麦克风，但输出不是蓝牙媒体 A2DP，还没守住，先确认车机蓝牙媒体已连接。")
                            .font(.footnote).foregroundStyle(.orange)
                    } else {
                        Text("输入不在本机麦克风，占位可能已被其他 App 抢走。")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                Text("实验功能：先占住「本机麦克风输入 + 蓝牙媒体输出」，再开滴滴导航，看车机还显不显示「通话中」。iOS 不保证第三方 App 能压住滴滴的路由，效果以实车为准。录音不保存。")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Card(title: "当前路由", symbol: "point.3.connected.trianglepath.dotted") {
                Text(model.routeTitle)
                    .font(.title3.weight(.semibold))
                HStack {
                    StatusPill(text: model.modeTitle, tint: Theme.sky)
                    StatusPill(
                        text: model.route.outputChannelCount > 0 ? "\(model.route.outputChannelCount) 个输出声道" : "声道未报告",
                        tint: Theme.lavender
                    )
                }
            }

            Card(title: "实时电平", symbol: "waveform", tint: Theme.sky) {
                LevelVisualizer(history: model.stack.monitor.history)
            }

            HStack(spacing: 14) {
                Card(title: "播放", symbol: "play.circle", tint: Theme.mint) {
                    Text(model.playbackTitle).font(.headline)
                }
                Card(title: "引擎", symbol: "cpu", tint: Theme.peach) {
                    Text(model.engineTitle).font(.headline)
                }
            }

            Card(title: "已连接设备", symbol: "hifispeaker.2", tint: Theme.mint) {
                MetricRow(label: "iOS 报告的端口数", value: "\(model.connectedCount)")
                ForEach(model.route.outputs) { device in
                    Label(device.name, systemImage: device.kind.symbol).font(.subheadline)
                }
            }

            Card(title: "快速音频测试", symbol: "speaker.wave.2", tint: Theme.peach) {
                Button {
                    if model.stack.engine.playback == .stopped { playback.play(signal: .stereo) } else { playback.stop() }
                } label: {
                    Text(model.stack.engine.playback == .stopped ? "播放立体声测试音" : "停止")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.route.outputs.isEmpty)
            }
        }
    }
}
