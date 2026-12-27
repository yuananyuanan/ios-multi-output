import SwiftUI

struct DeviceManagerView: View {
    let model: DeviceManagerViewModel

    var body: some View {
        Screen(title: "设备") {
            Card(title: "选择路由", symbol: "airplayaudio", tint: Theme.sky) {
                HStack {
                    Text("打开系统选择器，选 AirPlay 或蓝牙输出。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    RoutePickerButton().frame(width: 44, height: 44)
                }
            }

            Card(title: "当前输出", symbol: "speaker.wave.2", tint: Theme.mint) {
                if model.outputs.isEmpty { Text("无当前输出").foregroundStyle(.secondary) }
                ForEach(model.outputs) { DeviceRow(device: $0, model: model) }
                Text("iOS 只列出当前路由里的输出，空闲设备不会显示在这里。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Card(title: "输入", symbol: "mic", tint: Theme.lavender) {
                if model.inputs.isEmpty { Text("未报告输入").foregroundStyle(.secondary) }
                ForEach(model.inputs) { DeviceRow(device: $0, model: model) }
            }
        }
        .onAppear { model.refresh() }
        .refreshable { model.refresh() }
    }
}

private struct DeviceRow: View {
    let device: AudioDevice
    let model: DeviceManagerViewModel

    var body: some View {
        NavigationLink {
            DeviceDetailView(device: device, model: model)
        } label: {
            HStack {
                Image(systemName: device.kind.symbol)
                    .frame(width: 32, height: 32)
                    .foregroundStyle(Theme.lavender)
                    .background(Theme.lavender.opacity(0.12), in: Circle())
                VStack(alignment: .leading) {
                    Text(device.name).font(.subheadline.weight(.medium))
                    Text(device.kind.title).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(text: device.isActive ? "使用中" : "可用", tint: device.isActive ? Theme.mint : Theme.sky)
            }
            .foregroundStyle(.primary)
        }
    }
}

struct DeviceDetailView: View {
    let device: AudioDevice
    let model: DeviceManagerViewModel

    var body: some View {
        Screen(title: device.name) {
            Card(title: "设备", symbol: device.kind.symbol) {
                MetricRow(label: "类型", value: device.kind.title)
                MetricRow(label: "Direction", value: device.direction.rawValue.capitalized)
                MetricRow(label: "状态", value: device.isActive ? "在当前路由中" : "可用")
                MetricRow(label: "空间音频", value: device.isSpatialAudioEnabled ? "开" : "关")
                MetricRow(label: "硬件通话处理", value: device.hasHardwareVoiceCallProcessing ? "是" : "否")
                if device.direction == .output {
                    MetricRow(label: "\(model.mode.title)路由", value: model.eligibility(of: device).label)
                }
            }

            Card(title: "声道", symbol: "square.split.2x1", tint: Theme.mint) {
                if device.channels.isEmpty { Text("iOS 未报告").foregroundStyle(.secondary) }
                ForEach(device.channels, id: \.self) { MetricRow(label: "声道 \($0.number)", value: $0.name) }
            }

            if !device.dataSources.isEmpty {
                Card(title: "数据源", symbol: "list.bullet", tint: Theme.sky) {
                    ForEach(device.dataSources, id: \.self) { Text($0).font(.subheadline) }
                }
            }
        }
    }
}
