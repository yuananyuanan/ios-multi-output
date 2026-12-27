import SwiftUI
import UniformTypeIdentifiers

struct MultiOutputStudioView: View {
    let model: PlaybackViewModel
    @State private var isImporting = false

    private var stack: AudioStack { model.stack }

    var body: some View {
        @Bindable var engine = stack.engine

        Screen(title: "工作台") {
            Card(title: "路由模式", symbol: "arrow.triangle.branch", tint: Theme.sky) {
                Picker("路由模式", selection: Binding(get: { stack.routing.mode }, set: { stack.setMode($0) })) {
                    ForEach(RoutingMode.allCases.filter(\.isSupportedOnThisOS)) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(stack.routing.mode.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Card(title: "输出目标", symbol: "hifispeaker.2", tint: Theme.mint) {
                if model.destinations.isEmpty { Text("无当前输出").foregroundStyle(.secondary) }
                ForEach(model.destinations) { device in
                    Toggle(isOn: Binding(get: { model.isSelected(device) }, set: { model.setSelected(device, $0) })) {
                        VStack(alignment: .leading) {
                            Text(device.name)
                            Text(device.channels.isEmpty ? device.kind.title : "\(device.kind.title) · \(device.channels.count) ch")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!stack.routing.mode.usesChannelMap)
                }
                if !stack.routing.mode.usesChannelMap {
                    Text("切换到多路模式才能分别控制输出目标。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Card(title: "音频来源", symbol: "music.note", tint: Theme.peach) {
                Text(stack.source?.title ?? "未选择").font(.headline)
                HStack {
                    Button("选择文件") { isImporting = true }
                    Menu("测试信号") {
                        ForEach(TestSignal.allCases) { signal in
                            Button(signal.title) { stack.source = .signal(signal) }
                        }
                    }
                }
                .buttonStyle(.bordered)
            }

            Card(title: "播放", symbol: "play.circle", tint: Theme.lavender) {
                LevelVisualizer(history: stack.monitor.history)
                HStack {
                    Text(AudioFormatHelper.clock(model.position))
                    Spacer()
                    Text(AudioFormatHelper.clock(stack.engine.duration))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    Button(stack.engine.playback == .playing ? "暂停" : "播放") { model.playOrPause() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canPlay)
                    Button("停止") { model.stop() }
                        .buttonStyle(.bordered)
                        .disabled(stack.engine.playback == .stopped)
                    Spacer()
                    Toggle("静音", isOn: $engine.isMuted).labelsHidden().accessibilityLabel("静音本 App")
                    Image(systemName: stack.engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading) {
                    Text("App 音量").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $engine.masterVolume).accessibilityLabel("App 音量")
                    Text("系统音量").font(.caption).foregroundStyle(.secondary)
                    SystemVolumeSlider().frame(height: 34)
                }
            }

            Card(title: "同步", symbol: "metronome", tint: Theme.sky) {
                Text(model.syncStatus).font(.subheadline)
                MetricRow(label: "输出延迟", value: AudioFormatHelper.milliseconds(stack.session.snapshot.outputLatency))
                MetricRow(label: "I/O 缓冲", value: AudioFormatHelper.milliseconds(stack.session.snapshot.ioBufferDuration))
                MetricRow(label: "引擎时钟与系统差", value: stack.monitor.clockDriftPPM.map { "\($0.formatted(.number.precision(.fractionLength(1)))) ppm" } ?? "播放时才能测量")
            }

            Card(title: "路由组合", symbol: "tablecells", tint: Theme.peach) {
                ForEach(RouteCombination.reference) { combination in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(combination.name).font(.subheadline.weight(.medium))
                            Spacer()
                            StatusPill(text: combination.mode, tint: Theme.sky)
                        }
                        Text("\(combination.support.rawValue). \(combination.note)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): model.useFile(url)
            case .failure(let error): stack.report(error)
            }
        }
    }
}
