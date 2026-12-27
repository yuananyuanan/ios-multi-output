import SwiftUI

struct AudioTestLabView: View {
    let model: PlaybackViewModel
    @State private var heard: Set<String> = []
    @State private var verificationStarted = false

    private var stack: AudioStack { model.stack }

    var body: some View {
        Screen(title: "测试实验室") {
            Card(title: "信号", symbol: "waveform", tint: Theme.lavender) {
                ForEach(TestSignal.allCases) { signal in
                    Button {
                        model.play(signal: signal)
                    } label: {
                        Label(signal.title, systemImage: signal.symbol).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                }
                Button("停止", role: .destructive) { model.stop() }
                    .disabled(stack.engine.playback == .stopped)
            }

            Card(title: "延迟测量", symbol: "stopwatch", tint: Theme.peach) {
                Text("播放咔哒声并用麦克风监听，只测扬声器到麦克风的往返延迟，会停止当前播放。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                MetricRow(label: "上次结果", value: model.latencyResult ?? "未测量")
                Button(model.isMeasuringLatency ? "测量中…" : "测量延迟") {
                    Task { await model.measureLatency() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isMeasuringLatency)
            }

            Card(title: "路由验证", symbol: "checkmark.seal", tint: Theme.mint) {
                Text("播放测试音后，勾选你实际听到的输出。只有你的确认才算实测结果。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("播放验证音") {
                    heard = []
                    verificationStarted = true
                    model.play(signal: .stereo)
                }
                .buttonStyle(.bordered)

                ForEach(model.destinations.filter(model.isSelected)) { device in
                    Toggle("在 \(device.name) 听到", isOn: Binding(
                        get: { heard.contains(device.uid) },
                        set: { if $0 { heard.insert(device.uid) } else { heard.remove(device.uid) } }
                    ))
                    .disabled(!verificationStarted)
                }

                Button("保存结果") {
                    model.saveVerification(heard: heard, engineStarted: stack.engine.status != .idle || !heard.isEmpty)
                    verificationStarted = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(!verificationStarted)
            }

            Card(title: "兼容性日志", symbol: "tablecells", tint: Theme.sky) {
                if stack.log.records.isEmpty { Text("暂无设备结果").font(.subheadline).foregroundStyle(.secondary) }
                ForEach(stack.log.records.prefix(10)) { record in
                    VStack(alignment: .leading) {
                        Text("\(record.outputs.joined(separator: " + ")): \(record.outcome.rawValue)").font(.subheadline)
                        Text("\(record.deviceModel) · iOS \(record.systemVersion) · \(record.mode)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let error = stack.log.lastSaveError {
                    Text(error).font(.caption).foregroundStyle(Theme.peach)
                }
                if !stack.log.records.isEmpty {
                    ShareLink("导出为 Markdown", item: stack.log.markdown)
                }
            }
        }
    }
}
