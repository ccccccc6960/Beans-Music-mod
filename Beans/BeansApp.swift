import SwiftUI
import UIKit

@main
struct BeansApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var auth = AuthStore()
    @StateObject private var player = PlayerManager()
    @StateObject private var theme = ThemeStore.shared
    @StateObject private var favorites = FavoritesStore.shared
    /// 免责声明确认状态：未确认前主界面在模糊层下方可见，确认后移除门禁
    @AppStorage("beans.disclaimerAccepted") private var disclaimerAccepted = false
    @AppStorage("beans.language") private var languageRaw = AppLanguage.chinese.rawValue
    @State private var showEasterEgg = false
    @AppStorage("beans.deviceBlocked") private var deviceBlocked = false

    init() {
        // 主页暂停只应在设置页打开期间生效，避免异常退出后把暂停状态永久写入本地。
        UserDefaults.standard.set(false, forKey: "beans.pauseHomeRendering")
        // 锁屏播放器设置行已删，系统 Now Playing 始终开启。
        UserDefaults.standard.set(true, forKey: "beans.nowPlaying.enabled.v1")
        // 刷新率默认跟随系统，强制高刷新率由独立开关控制。
        HighRefreshKeeper.registerDefaults()
        HighRefreshKeeper.shared.configureFromDefaults()
        UserDefaults.standard.register(defaults: [
            "beans.uiStyle": BeansUIStyle.liquid.rawValue,
            "beans.coverPlayerStyle": BeansCoverPlayerStyle.appleMusic.rawValue,
            "beans.appleMusic.showVolume": false,
            "beans.homeHideUsername": true,
            "beans.homeHeaderHideSort": true,
            "beans.homeHeaderHideRefresh": true,
            PlatformPreferenceStore.hidePickerKey: true,
            "beans.homeWallpaperBlur": 0.0,
            "beans.haptics.enabled": true,
            "beans.playback.autoResumeLast": false,
            "beans.playback.autoSkipOnFailure": true,
            "beans.nowPlaying.enabled.v1": true
        ])
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environmentObject(auth)
                    .environmentObject(player)
                    .environmentObject(theme)
                    .environmentObject(favorites)
                // 未确认前展示首次使用引导页（分页引导 + 免责确认）
                if !disclaimerAccepted {
                    OnboardingView { disclaimerAccepted = true }
                }
                if deviceBlocked {
                    Color.black.opacity(0.55).ignoresSafeArea().zIndex(200)
                        .alert("设备已被拉黑", isPresented: .constant(true)) {
                            Button("确认并退出") { exit(0) }
                        } message: { Text("当前设备已被限制使用，确认后将退出应用。") }
                }
                if showEasterEgg {
                    EasterEggOverlay {
                        showEasterEgg = false
                    }
                    .transition(.opacity)
                    .zIndex(100)
                }
            }
            .environment(\.locale, Locale(identifier: languageRaw))
            .onReceive(NotificationCenter.default.publisher(for: .beansEasterEggRequested)) { _ in
                guard !showEasterEgg else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    showEasterEgg = true
                }
            }
            .onAppear {
                BeansCarPlayCoordinator.shared.configure(player: player)
                KugouDailyVIPManager.shared.runIfNeeded()
            }
            .task {
                // 先让系统完成首帧，再恢复仅影响已安装用户的数据与媒体偏好。
                await Task.yield()
                player.restorePersistedPlayMode()
                player.resumePersistedPlaybackIfEnabled()
                FontManager.reinstallIfNeeded()
                theme.restoreWallpapersIfNeeded()
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else { return }
                KugouDailyVIPManager.shared.runIfNeeded()
            }
        }
    }
}
