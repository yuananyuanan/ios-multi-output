import SwiftUI

struct DiagnosticsView: View {
    let stack: AudioStack
    let playback: PlaybackViewModel

    var body: some View {
        let snapshot = stack.session.snapshot

        Screen(title: "诊断") {
            NavigationLink {
                AudioTestLabView(model: playback)
            } label: {
                Card(title: "音频测试实验室", symbol: "tuningfork", tint: Theme.peach) {
                    Text("声道测试、扫频、噪声、延迟与路由验证。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.primary)

            Card(title: "音频会话", symbol: "slider.vertical.3", tint: Theme.sky) {
                MetricRow(label: "类别", value: snapshot.category)
                MetricRow(label: "模式", value: snapshot.mode)
                MetricRow(label: "采样率", value: AudioFormatHelper.hertz(snapshot.sampleRate))
                MetricRow(label: "输出声道", value: "\(snapshot.outputChannels) of \(snapshot.maximumOutputChannels)")
                MetricRow(label: "I/O 缓冲", value: AudioFormatHelper.milliseconds(snapshot.ioBufferDuration))
                MetricRow(label: "输出延迟", value: AudioFormatHelper.milliseconds(snapshot.outputLatency))
                MetricRow(label: "输入延迟", value: AudioFormatHelper.milliseconds(snapshot.inputLatency))
                MetricRow(label: "引擎呈现延迟", value: AudioFormatHelper.milliseconds(stack.engine.presentationLatency))
                MetricRow(label: "中断次数", value: "\(stack.monitor.interruptionCount)")
                MetricRow(label: "其他音频播放中", value: snapshot.isOtherAudioPlaying ? "是" : "否")
            }

            EventCard(title: "路由变化记录", symbol: "arrow.triangle.swap", tint: Theme.mint, events: stack.monitor.routeHistory)
            EventCard(title: "错误日志", symbol: "exclamationmark.triangle", tint: Theme.peach, events: stack.monitor.errors)
            EventCard(title: "全部事件", symbol: "list.bullet.rectangle", tint: Theme.lavender, events: stack.monitor.events)
        }
        .onAppear { stack.session.refreshSnapshot() }
    }
}

private struct EventCard: View {
    let title: String
    let symbol: String
    let tint: Color
    let events: [DiagnosticEvent]

    var body: some View {
        Card(title: title, symbol: symbol, tint: tint) {
            if events.isEmpty { Text("暂无记录").font(.subheadline).foregroundStyle(.secondary) }
            ForEach(events.prefix(12)) { event in
                VStack(alignment: .leading) {
                    Text(event.message).font(.subheadline)
                    Text(event.date.formatted(date: .omitted, time: .standard))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
