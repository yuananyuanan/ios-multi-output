import SwiftUI

struct RootView: View {
    let stack: AudioStack
    @State private var dashboard: DashboardViewModel
    @State private var devices: DeviceManagerViewModel
    @State private var playback: PlaybackViewModel
    @State private var settings: SettingsViewModel

    init(stack: AudioStack) {
        self.stack = stack
        _dashboard = State(initialValue: DashboardViewModel(stack: stack))
        _devices = State(initialValue: DeviceManagerViewModel(stack: stack))
        _playback = State(initialValue: PlaybackViewModel(stack: stack))
        _settings = State(initialValue: SettingsViewModel(stack: stack))
    }

    var body: some View {
        TabView {
            NavigationStack { DashboardView(model: dashboard, playback: playback) }
                .tabItem { Label("首页", systemImage: "gauge.with.dots.needle.33percent") }
            NavigationStack { DeviceManagerView(model: devices) }
                .tabItem { Label("设备", systemImage: "hifispeaker.2") }
            NavigationStack { MultiOutputStudioView(model: playback) }
                .tabItem { Label("工作台", systemImage: "slider.horizontal.3") }
            NavigationStack { DiagnosticsView(stack: stack, playback: playback) }
                .tabItem { Label("诊断", systemImage: "waveform.path.ecg") }
            NavigationStack { SettingsView(model: settings) }
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .tint(Theme.lavender)
        .alert("音频出错", isPresented: Binding(
            get: { stack.errorMessage != nil },
            set: { if !$0 { stack.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(stack.errorMessage ?? "")
        }
        .task { stack.start() }
    }
}
