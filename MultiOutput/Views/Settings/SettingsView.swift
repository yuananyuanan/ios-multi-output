import SwiftUI

struct SettingsView: View {
    @Bindable var model: SettingsViewModel

    var body: some View {
        Form {
            Section {
                Picker("采样率", selection: $model.configuration.preferredSampleRate) {
                    Text("系统默认").tag(Double?.none)
                    ForEach(SettingsViewModel.sampleRates, id: \.self) { Text(AudioFormatHelper.hertz($0)).tag(Double?.some($0)) }
                }
                Picker("缓冲", selection: $model.configuration.preferredBufferMilliseconds) {
                    Text("系统默认").tag(Double?.none)
                    ForEach(SettingsViewModel.bufferSizes, id: \.self) { Text("\(Int($0)) ms").tag(Double?.some($0)) }
                }
                LabeledContent("当前采样率", value: AudioFormatHelper.hertz(model.grantedSampleRate))
                LabeledContent("当前缓冲", value: AudioFormatHelper.milliseconds(model.grantedBuffer))
            } header: {
                Text("音频质量")
            } footer: {
                Text("这些只是请求值，最终由 iOS 按当前硬件决定。")
            }

            Section {
                Toggle("与其他 App 混音", isOn: $model.configuration.mixWithOthers)
            } header: {
                Text("音频会话")
            } footer: {
                Text("不适用于双路模式。有开发者报告与多路模式同开可能导致音量键失效。")
            }

            Section("测试音") {
                LabeledContent("频率") {
                    Stepper("\(Int(model.configuration.toneFrequency)) Hz", value: $model.configuration.toneFrequency, in: 100...8_000, step: 100)
                }
                LabeledContent("电平") {
                    Slider(value: $model.configuration.toneLevel, in: 0.05...0.5).accessibilityLabel("测试音电平")
                }
                LabeledContent("时长") {
                    Stepper("\(Int(model.configuration.signalDuration)) s", value: $model.configuration.signalDuration, in: 1...30)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("设置")
    }
}
