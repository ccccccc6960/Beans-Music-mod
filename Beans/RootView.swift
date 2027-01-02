import SwiftUI
import UIKit

enum RootTab: String, CaseIterable, Identifiable {
    case discover
    case playlists
    case library
    case profile
    case search

    var id: String { rawValue }

    var title: String {
        switch self {
        case .discover: return "主页"
        case .playlists: return "精选"
        case .library: return "歌单"
        case .profile: return "我的"
        case .search: return "搜索"
        }
    }

    /// 底栏一体：全部使用同一套填充式 SF Symbols，歌单图标与其它项同风格同尺寸。
    func icon(for style: BeansTabIconStyle) -> String {
        switch self {
        case .discover: return "house.fill"
        case .playlists: return "square.grid.2x2.fill"
        case .library: return "music.note.list"
        case .profile: return "person.circle.fill"
        case .search: return "magnifyingglass"
        }
    }

    func assetName(for style: BeansTabIconStyle) -> String? { nil }

    static let bottomTabs: [RootTab] = [.discover, .playlists, .library, .profile, .search]
}
private struct SidebarPlaylistGroup: Identifiable {
    let id: String
    let title: String
    let playlists: [Playlist]
}

/// Keeps the legacy tab hierarchy tied to one stable state value instead of
/// rebuilding it from several AppStorage bindings during a presentation.
struct BeansTabVisibility: Equatable {
    static let didChangeNotification = Notification.Name("beans.tabVisibilityDidChange")

    var discover = true
    var playlists = true
    var library = true
    var profile = true
    var search = true

    static func load(defaults: UserDefaults = .standard) -> Self {
        Self(
            discover: value(for: "beans.tab.discover.visible", defaults: defaults),
            playlists: value(for: "beans.tab.playlists.visible", defaults: defaults),
            library: value(for: "beans.tab.library.visible", defaults: defaults),
            profile: value(for: "beans.tab.profile.visible", defaults: defaults),
            search: value(for: "beans.tab.search.visible", defaults: defaults)
        )
    }

    mutating func setVisible(_ isVisible: Bool, for tab: RootTab) {
        switch tab {
        case .discover: discover = isVisible
        case .playlists: playlists = isVisible
        case .library: library = isVisible
        case .profile: profile = true // 我的常驻底栏，不可隐藏
        case .search: search = isVisible
        }
    }

    func isVisible(_ tab: RootTab) -> Bool {
        switch tab {
        case .discover: discover
        case .playlists: playlists
        case .library: library
        case .profile: true // 我的常驻底栏
        case .search: search
        }
    }

    func save(defaults: UserDefaults = .standard) {
        defaults.set(discover, forKey: "beans.tab.discover.visible")
        defaults.set(playlists, forKey: "beans.tab.playlists.visible")
        defaults.set(library, forKey: "beans.tab.library.visible")
        defaults.set(true, forKey: "beans.tab.profile.visible")
        defaults.set(search, forKey: "beans.tab.search.visible")
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    private static func value(for key: String, defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: key) != nil else { return true }
        return defaults.bool(forKey: key)
    }
}
struct RootView: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var favorites: FavoritesStore
    @ObservedObject private var platformPrefs = PlatformPreferenceStore.shared
    @ObservedObject private var localLibrary = LocalLibraryStore.shared
    @ObservedObject private var tabBarMinimize = BeansTabBarMinimizeController.shared
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var kugouAuth = KugouMusicAuth.shared
    @AppStorage("beans.themeMode") private var themeModeRaw = BeansThemeMode.system.rawValue

    @State private var selection: RootTab = .discover
    @State private var showPlayer = false
    @Namespace private var nowPlayingTransition
    @AppStorage("beans.disclaimerAccepted") private var disclaimerAccepted = false
    /// 底栏是否显示文字（关闭后只显示图标）
    @AppStorage("beans.tabLabelsVisible") private var tabLabelsVisible = true
    @AppStorage("beans.tabIconStyle") private var tabIconStyleRaw = BeansTabIconStyle.sfSymbols.rawValue
    @State private var tabVisibility = BeansTabVisibility.load()
    @AppStorage("beans.queueOverlayPresented") private var queueOverlayPresented = false
    @AppStorage("beans.homeSource") private var homeSourceRaw = SearchProvider.netease.rawValue
    /// 强制高刷新率：用于修复部分页面被系统稳定在 60Hz 的问题。
    @AppStorage("beans.enableHighRefresh120") private var enableHighRefresh = true
    @AppStorage("beans.legacyTabCornerRadius") private var legacyTabCornerRadius = 32.0
    @AppStorage("beans.legacyTabWidth") private var legacyTabWidth = 356.0
    @AppStorage("beans.legacyTabOffsetX") private var legacyTabOffsetX = 0.0
    @AppStorage("beans.legacyTabOffsetY") private var legacyTabOffsetY = 0.0
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.liquid.rawValue
    @AppStorage("beans.disableLiquidGlass") private var disableLiquidGlass = false
    @AppStorage("beans.homeWallpaperBlur") private var homeWallpaperBlur = 0.0
    @State private var showWhatsNew = false
    @State private var updateInfo: UpdateChecker.ReleaseInfo?
    @State private var showUpdateAlert = false
    @State private var showHomePlatformMenu = false
    @State private var sidebarRemotePlaylists: [Playlist] = []
    @State private var sidebarLocalPlaylist: LocalPlaylist?

    private var tabIconStyle: BeansTabIconStyle {
        BeansTabIconStyle(rawValue: tabIconStyleRaw) ?? .sfSymbols
    }

    private var visibleTabs: [RootTab] {
        if usesStableTabHierarchy {
            return RootTab.bottomTabs
        }
        return RootTab.bottomTabs.filter { tabVisibility.isVisible($0) }
    }

    private func isTabVisible(_ tab: RootTab) -> Bool {
        if usesStableTabHierarchy {
            return true
        }
        return tabVisibility.isVisible(tab)
    }

    /// Older tab hosts are not safe to mutate while another full-screen
    /// interface is being presented. Keep their identity fixed; tab visibility
    /// remains configurable on the newer host.
    private var usesStableTabHierarchy: Bool {
        false
    }

    private func normalizeTabSelection() {
        guard !visibleTabs.isEmpty else {
            tabVisibility = BeansTabVisibility()
            tabVisibility.save()
            selection = .discover
            return
        }
        if !isTabVisible(selection) {
            selection = visibleTabs[0]
        }
    }
    @State private var sidebarPlaylist: Playlist?
    @State private var showSidebarQueue = false
    @State private var sidebarPlaylistsExpanded = true
    private var themeMode: BeansThemeMode {
        BeansThemeMode(rawValue: themeModeRaw) ?? .system
    }

    private var usesSystemFloatingTabBar: Bool {
        if #available(iOS 26, *) { return true }
        return false
    }

    private var legacyTabResolvedWidth: CGFloat {
        min(CGFloat(legacyTabWidth), max(300, UIScreen.main.bounds.width - 28))
    }

    /// Full-width by default; retain the existing width adjustment when it was
    /// explicitly changed in settings.
    private var legacyTabCustomWidth: CGFloat? {
        abs(legacyTabWidth - 356) > 0.5 ? legacyTabResolvedWidth : nil
    }

    private var isNativeClean: Bool {
        BeansUIStyle(rawValue: uiStyleRaw) == .nativeClean
    }

    private var usesPadSidebar: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    private var usesSystemPlayerDismissal: Bool {
        // Preserve the native interactive dismissal on iOS 26. The local
        // offset fallback exposes the root surface during a drag, which can
        // flash white when a custom wallpaper has not drawn underneath yet.
        if #available(iOS 26.0, *) { return true }
        return false
    }

    var body: some View {
        let _ = theme.accent
        GeometryReader { proxy in
            let isPadLandscape = usesPadSidebar && proxy.size.width > proxy.size.height

            ZStack {
                if isPadLandscape {
                    iPadSidebarRoot
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else if #available(iOS 26.0, *) {
                    // 系统 TabView 只管内容与 selection，系统 tabBar 隐藏；
                    // 底栏用液态玻璃（glassEffect）自绘：展开一体胶囊，
                    // 收起左圆 + 播放条 + 右圆搜索三块分开。系统栏做不到这个组合
                    // （role:.search 展开会拆开、accessory 塞搜索圆会挤成一条），不要再试。
                    ZStack(alignment: .bottom) {
                        nativeTabs(isPadLandscape: false)
                        BeansLiquidBottomBar(
                            tabs: visibleTabs,
                            selection: $selection,
                            labelsVisible: tabLabelsVisible,
                            iconStyle: tabIconStyle,
                            searchTabVisible: tabVisibility.search,
                            hasSong: player.currentSong != nil && !queueOverlayPresented,
                            showPlayer: $showPlayer,
                            transitionNamespace: nowPlayingTransition,
                            onHomeLongPress: { showHomePlatformMenu = true }
                        )
                        .environmentObject(player)
                        .environmentObject(player.clock)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else {
                    legacyRootTabs
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                }
            }
            .animation(
                .spring(response: 0.42, dampingFraction: 0.86, blendDuration: 0.08),
                value: isPadLandscape
            )
        }
        .background {
            TabBarAppearanceConfigurator(
                hidesSystemTabBarOnLegacy: !usesSystemFloatingTabBar,
                onHomeLongPress: { showHomePlatformMenu = true }
            )
        }
        .background {
            BeansEdgeSwipeBackConfigurator()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .background {
            HighRefreshConfigurator()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .preferredColorScheme(themeMode.colorScheme)
        .confirmationDialog("主页平台", isPresented: $showHomePlatformMenu, titleVisibility: .visible) {
            platformSelectionMenu
        }
        .fullScreenCover(isPresented: $showPlayer) {
            if #available(iOS 18.0, *) {
                playerPresentation
                    .navigationTransition(
                        .zoom(
                            sourceID: BeansNowPlayingTransitionID.surface,
                            in: nowPlayingTransition
                        )
                    )
            } else if #available(iOS 16.4, *) {
                playerPresentation
            } else {
                playerPresentation
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: player.currentSong?.id)
        .animation(.easeInOut(duration: 0.22), value: selection)
        .onChange(of: selection) { _ in
            // 切页先展开底栏，避免上一页收起状态带到新页且滑不出来。
            tabBarMinimize.expand()
        }
        .onChange(of: player.currentSong?.id) { songID in
            // 无歌时底栏不收起成空；新歌开始也先展开。
            if songID == nil { tabBarMinimize.expand() }
        }
        .overlay(alignment: .bottom) {
            ToastView(center: ToastCenter.shared)
        }
        .onAppear {
            if disclaimerAccepted, ChangelogStore.shouldShowWhatsNew {
                showWhatsNew = true
            }
            HighRefreshKeeper.shared.configure(enabled: enableHighRefresh)
            normalizeTabSelection()
        }
        .onChange(of: enableHighRefresh) { enabled in
            HighRefreshKeeper.shared.configure(enabled: enabled)
        }
        .onChange(of: disclaimerAccepted) { accepted in
            if accepted, ChangelogStore.shouldShowWhatsNew {
                showWhatsNew = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BeansTabVisibility.didChangeNotification)) { _ in
            tabVisibility = BeansTabVisibility.load()
            normalizeTabSelection()
        }
        .onReceive(NotificationCenter.default.publisher(for: .beansSearchBackRequested)) { _ in
            withAnimation(.easeInOut(duration: 0.22)) {
                selection = .discover
            }
        }
        .sheet(isPresented: $showWhatsNew) {
            WhatsNewSheet()
        }
        .sheet(item: $sidebarLocalPlaylist) { playlist in
            LocalPlaylistDetailSheet(playlistID: playlist.id)
                .environmentObject(player)
                .environmentObject(auth)
                .environmentObject(theme)
        }
        .sheet(item: $sidebarPlaylist) { playlist in
            PlaylistView(playlist: playlist)
                .environmentObject(player)
                .environmentObject(auth)
                .environmentObject(theme)
        }
        .sheet(isPresented: $showSidebarQueue) {
            QueueView()
                .environmentObject(player)
                .environmentObject(theme)
        }
        .task(id: disclaimerAccepted) {
            guard disclaimerAccepted else { return }
            if let info = await UpdateChecker.checkIfNeeded() {
                updateInfo = info
                showUpdateAlert = true
            }
        }
        .overlay {
            if showUpdateAlert, let info = updateInfo {
                UpdatePromptOverlay(
                    info: info,
                    onOpen: {
                        showUpdateAlert = false
                        UIApplication.shared.open(info.htmlURL)
                    },
                    onRemindLater: {
                        UpdateChecker.suppress(version: info.version)
                        showUpdateAlert = false
                    },
                    onDismiss: {
                        showUpdateAlert = false
                    }
                )
                .transition(.opacity)
                .zIndex(20)
            }
        }
    }

    private var legacyFloatingTabBar: some View {
        customBottomBar
            .offset(x: CGFloat(legacyTabOffsetX), y: CGFloat(legacyTabOffsetY))
    }

    /// 自绘底栏两态：
    /// - 展开：播放条在上，主页/歌单/我的/搜索四项在同一玻璃胶囊里（一体，搜索不分离）。
    /// - 收起（上滑）：左圆=当前页图标，中间=播放条，右圆=搜索；下滑或回顶恢复展开。
    /// 状态由 BeansTabBarMinimizeController 按各页滚动方向驱动。
    private var customBottomBar: some View {
        VStack(spacing: 8) {
            if tabBarMinimize.isExpanded {
                if player.currentSong != nil && !queueOverlayPresented {
                    MiniPlayerView(
                        showPlayer: $showPlayer,
                        presentation: .dock,
                        transitionNamespace: nowPlayingTransition
                    )
                    .environmentObject(player.clock)
                    .padding(.horizontal, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                GlassTabBar(
                    items: visibleTabs.map {
                        GlassTabBar.Item(
                            tab: $0,
                            title: LocalizedStringKey($0.title),
                            icon: $0.icon(for: tabIconStyle),
                            assetName: $0.assetName(for: tabIconStyle)
                        )
                    },
                    selection: $selection,
                    labelsVisible: tabLabelsVisible,
                    accentIsNativeClean: isNativeClean,
                    onHomeLongPress: { showHomePlatformMenu = true },
                    iconSize: 22,
                    isRoundedStyle: tabIconStyle == .rounded
                ) { _ in
                    BeansHaptics.select()
                }
                .frame(width: legacyTabCustomWidth)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            } else {
                HStack(spacing: 10) {
                    collapsedCircleButton(
                        icon: selection.icon(for: tabIconStyle),
                        tint: Color.red,
                        label: LocalizedStringKey(selection.title)
                    ) {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                            tabBarMinimize.expand()
                        }
                    }

                    if player.currentSong != nil && !queueOverlayPresented {
                        MiniPlayerView(
                            showPlayer: $showPlayer,
                            presentation: .dock,
                            transitionNamespace: nowPlayingTransition
                        )
                        .environmentObject(player.clock)
                    } else {
                        Button {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                                tabBarMinimize.expand()
                            }
                        } label: {
                            Text(LocalizedStringKey(selection.title))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.primary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                                .background { Capsule().fill(.regularMaterial) }
                                .overlay {
                                    Capsule().strokeBorder(
                                        Color.primary.opacity(0.08), lineWidth: 0.5
                                    )
                                }
                        }
                        .buttonStyle(.plain)
                    }

                    collapsedCircleButton(
                        icon: "magnifyingglass",
                        tint: selection == .search ? Color.red : Color.secondary,
                        label: "搜索"
                    ) {
                        BeansHaptics.select()
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                            selection = .search
                            tabBarMinimize.expand()
                        }
                    }
                }
                .padding(.horizontal, 12)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            }
        }
        .padding(.bottom, 6)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(
            .spring(response: 0.42, dampingFraction: 0.84),
            value: tabBarMinimize.isExpanded
        )
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: player.currentSong?.id)
    }

    private func collapsedCircleButton(
        icon: String,
        tint: Color,
        label: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 56, height: 56)
                .background {
                    if #available(iOS 26.0, *) {
                        BeansGlass(shape: Circle(), forceLiquid: true)
                    } else {
                        Circle().fill(.regularMaterial)
                    }
                }
                .overlay {
                    Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var platformSelectionMenu: some View {
        let current = SearchProvider(rawValue: homeSourceRaw) ?? platformPrefs.enabledSearchProviders.first ?? .netease
        Text("主页平台")
        ForEach(platformPrefs.enabledSearchProviders) { provider in
            Button {
                BeansHaptics.select()
                homeSourceRaw = provider.rawValue
            } label: {
                Label(LocalizedStringKey(provider.rawValue), systemImage: provider == current ? "checkmark" : provider.icon)
            }
        }
    }

    @ViewBuilder
    private var playerPresentation: some View {
        BeansNowPlayingPresentation(
            isPresented: $showPlayer,
            usesSystemInteractiveDismissal: usesSystemPlayerDismissal
        ) {
            PlayerView(isPresented: $showPlayer)
                .environmentObject(favorites)
                .environmentObject(player)
                .environmentObject(player.clock)
                .environmentObject(auth)
        }
    }

    /// iOS 26 的系统 Tab 容器：仅 iPad 横屏使用系统侧边栏。
    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeTabs(isPadLandscape: Bool) -> some View {
        if isPadLandscape {
            nativeTabContent(isPadLandscape: true)
                .tabViewStyle(.sidebarAdaptable)
        } else {
            nativeTabContent(isPadLandscape: false)
        }
    }

    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeTabContent(isPadLandscape: Bool) -> some View {
        dynamicNativeTabContent(isPadLandscape: isPadLandscape)
    }

    /// This matches the fixed native tab tree used before tab visibility was
    /// introduced. In particular, iOS 26 must not receive a conditional Tab
    /// child list while it is presenting another screen.
    @available(iOS 26.0, *)
    private func stableNativeTabContent(isPadLandscape: Bool) -> some View {
        TabView(selection: $selection) {
            Tab(value: .discover) {
                DiscoverView()
            } label: {
                nativeTabLabel(.discover)
            }


            Tab(value: .playlists) {
                PlaylistSquareView()
            } label: {
                nativeTabLabel(.playlists)
            }

            Tab(value: .library) {
                LibraryView()
            } label: {
                nativeTabLabel(.library)
            }

            Tab(value: .profile) {
                ProfileView()
            } label: {
                nativeTabLabel(.profile)
            }

            Tab(value: .search) {
                SearchView()
            } label: {
                nativeTabLabel(.search)
            }
        }
        .tint(Color.red)
        .toolbar(.hidden, for: .tabBar)
    }

    @available(iOS 26.0, *)
    private func dynamicNativeTabContent(isPadLandscape: Bool) -> some View {
        TabView(selection: $selection) {
            if tabVisibility.discover {
                Tab(value: .discover) {
                    DiscoverView()
                } label: {
                    nativeTabLabel(.discover)
                }
            }


            if tabVisibility.playlists {
                Tab(value: .playlists) {
                    PlaylistSquareView()
                } label: {
                    nativeTabLabel(.playlists)
                }
            }

            if tabVisibility.library {
                Tab(value: .library) {
                    LibraryView()
                } label: {
                    nativeTabLabel(.library)
                }
            }

            // 我的常驻底栏，不受底部栏显示开关影响
            Tab(value: .profile) {
                ProfileView()
            } label: {
                nativeTabLabel(.profile)
            }

            if tabVisibility.search {
                Tab(value: .search) {
                    SearchView()
                } label: {
                    nativeTabLabel(.search)
                }
            }
        }
        .tint(Color.red)
        .toolbar(.hidden, for: .tabBar)
    }

    private func nativeTabTitle(_ tab: RootTab) -> LocalizedStringKey {
        tabLabelsVisible ? LocalizedStringKey(tab.title) : LocalizedStringKey("")
    }

    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeTabLabel(_ tab: RootTab) -> some View {
        Label {
            Text(nativeTabTitle(tab))
        } icon: {
            if let assetName = tab.assetName(for: tabIconStyle) {
                Image(assetName)
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 25, height: 25)
            } else {
                Image(systemName: tab.icon(for: tabIconStyle))
                    .font(.system(size: 22, weight: .semibold))
            }
        }
    }

    /// iPad 横屏侧栏：页面复用原有 Tab 内容，歌单与播放列表固定在左侧。
    private var iPadSidebarRoot: some View {
        GeometryReader { proxy in
            ZStack {
                // iPad 横屏只绘制一次完整主页背景，侧栏和迷你播放器都在这张背景之上合成。
                GlassBackdrop(
                    customColor: theme.customBackground,
                    homeMode: true,
                    wallpaperBlur: CGFloat(homeWallpaperBlur)
                )

                HStack(spacing: 0) {
                    iPadSidebar(
                        safeAreaInsets: proxy.safeAreaInsets,
                        reservesMiniPlayerSpace: player.currentSong != nil
                    )
                        .frame(width: min(max(proxy.size.width * 0.17, 176), 228))
                        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        .padding(.leading, 10)
                        .padding(.vertical, 10)
                        .padding(.trailing, 8)

                    // 迷你播放器悬浮在页面之上，而不是占用主页的底部布局空间。
                    // 这样滚动到下方的首页内容会作为玻璃胶囊的真实底图参与合成。
                    ZStack(alignment: .bottom) {
                        activeTabPage(usesSharedRootBackdrop: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if player.currentSong != nil && !queueOverlayPresented {
                            MiniPlayerView(
                                showPlayer: $showPlayer,
                                presentation: .dock,
                                transitionNamespace: nowPlayingTransition
                            )
                                .environmentObject(player.clock)
                                .padding(.horizontal, 16)
                                .padding(.bottom, max(10, proxy.safeAreaInsets.bottom + 4))
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: selection)
        .animation(.easeInOut(duration: 0.25), value: player.currentSong?.identityKey)
    }

    private func iPadSidebar(
        safeAreaInsets: EdgeInsets,
        reservesMiniPlayerSpace: Bool
    ) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                Text("音乐")
                    .font(BeansFont.appFont(30, .bold))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)

                ForEach(visibleTabs) { tab in
                    iPadSidebarItem(tab)
                }

                Divider()
                    .overlay(Color.primary.opacity(0.12))
                    .padding(.vertical, 8)

                sidebarSectionHeader("歌单", isExpanded: $sidebarPlaylistsExpanded)

                if sidebarPlaylistsExpanded {
                    Button {
                        selectSidebarTab(.library)
                    } label: {
                        sidebarSystemRow(title: "所有歌单", systemName: "square.grid.2x2")
                    }
                    .buttonStyle(.plain)

                    if !localLibrary.playlists.isEmpty {
                        sidebarSubheading("本地歌单")
                        ForEach(Array(localLibrary.playlists.prefix(5))) { playlist in
                            sidebarLocalPlaylistRow(playlist)
                        }
                    }

                    ForEach(sidebarRemotePlaylistGroups) { group in
                        sidebarSubheading(group.title)
                        ForEach(Array(group.playlists.prefix(5))) { playlist in
                            sidebarRemotePlaylistRow(playlist)
                        }
                    }

                    if localLibrary.playlists.isEmpty && sidebarRemotePlaylistGroups.isEmpty {
                        Text("暂无已同步歌单")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.primary.opacity(0.48))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                }

                Divider()
                    .overlay(Color.primary.opacity(0.12))
                    .padding(.vertical, 8)

                sidebarSectionHeader("播放列表", isExpanded: .constant(true), showsToggle: false)
                Button {
                    BeansHaptics.tap()
                    showSidebarQueue = true
                } label: {
                    sidebarSystemRow(title: "所有播放列表", systemName: "list.number")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.top, max(24, safeAreaInsets.top + 10))
            .padding(
                .bottom,
                max(24, safeAreaInsets.bottom + (reservesMiniPlayerSpace ? 72 : 10))
            )
        }
        .task(id: "\(auth.user?.uid ?? 0)-\(qqAuth.isLoggedIn)-\(kugouAuth.userId)") {
            await loadSidebarPlaylists()
        }
        .background {
            if #available(iOS 26.0, *) {
                if disableLiquidGlass {
                    Rectangle().fill(.regularMaterial)
                } else {
                    GlassEffectContainer {
                        Rectangle()
                            .fill(.clear)
                            .glassEffect(.regular, in: .rect)
                    }
                }
            } else {
                Rectangle()
                    .fill(.regularMaterial)
            }
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 0.5)
        }
    }

    private var sidebarRemotePlaylistGroups: [SidebarPlaylistGroup] {
        var groups: [SidebarPlaylistGroup] = []
        let netease = auth.playlists.filter { $0.source == .netease }
        let qq = sidebarRemotePlaylists.filter { $0.source == .qq }
        let kugou = sidebarRemotePlaylists.filter { $0.source == .kugou }
        if !netease.isEmpty {
            groups.append(SidebarPlaylistGroup(id: "netease", title: "网易云音乐", playlists: netease))
        }
        if !qq.isEmpty {
            groups.append(SidebarPlaylistGroup(id: "qq", title: "QQ音乐", playlists: qq))
        }
        if !kugou.isEmpty {
            groups.append(SidebarPlaylistGroup(id: "kugou", title: "酷狗音乐", playlists: kugou))
        }
        return groups
    }

    private func sidebarSectionHeader(
        _ title: String,
        isExpanded: Binding<Bool>,
        showsToggle: Bool = true
    ) -> some View {
        Button {
            guard showsToggle else { return }
            BeansHaptics.select()
            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                isExpanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(BeansFont.appFont(19, .bold))
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
                if showsToggle {
                    Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.beansAmber)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .disabled(!showsToggle)
    }

    private func sidebarSubheading(_ title: String) -> some View {
        Text(title)
            .font(BeansFont.appFont(11, .semibold))
            .foregroundStyle(Color.primary.opacity(0.48))
            .padding(.leading, 14)
            .padding(.top, 7)
            .padding(.bottom, 1)
    }

    private func sidebarSystemRow(title: String, systemName: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.beansAmber)
                .frame(width: 26, height: 26)
            Text(title)
                .font(BeansFont.appFont(14, .medium))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 42)
        .contentShape(Rectangle())
    }

    private func sidebarLocalPlaylistRow(_ playlist: LocalPlaylist) -> some View {
        Button {
            BeansHaptics.tap()
            selectSidebarTab(.library)
            sidebarLocalPlaylist = playlist
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 26, height: 26)
                    .background(Color.beansAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Text(beansSongCountText(playlist.songs.count))
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.primary.opacity(0.48))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sidebarRemotePlaylistRow(_ playlist: Playlist) -> some View {
        Button {
            BeansHaptics.tap()
            selectSidebarTab(.library)
            sidebarPlaylist = playlist
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: playlist.coverURL, size: 30, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Text(beansSongCountText(playlist.trackCount))
                        .font(BeansFont.appFont(10))
                        .foregroundStyle(Color.primary.opacity(0.48))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func selectSidebarTab(_ tab: RootTab) {
        guard selection != tab else { return }
        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
            selection = tab
        }
    }

    @MainActor
    private func loadSidebarPlaylists() async {
        var loaded: [Playlist] = []

        if platformPrefs.isEnabled(SearchProvider.qq), qqAuth.isLoggedIn {
            let accountID = qqAuth.rawUin.isEmpty ? qqAuth.playlistUin : qqAuth.rawUin
            if let cached = SyncedPlaylistCache.shared.cachedPlaylists(source: .qq, accountID: accountID) {
                loaded.append(contentsOf: cached.playlists)
                if BeansNetworkStatus.shared.isReachable,
                   let list = try? await QQMusicAPI.shared.userPlaylists(uin: qqAuth.uin), !list.isEmpty {
                    loaded = loaded.filter { $0.source != .qq }
                    loaded.append(contentsOf: list)
                    SyncedPlaylistCache.shared.savePlaylists(list, source: .qq, accountID: accountID)
                }
            } else if let list = try? await QQMusicAPI.shared.userPlaylists(uin: qqAuth.uin), !list.isEmpty {
                loaded.append(contentsOf: list)
                SyncedPlaylistCache.shared.savePlaylists(list, source: .qq, accountID: accountID)
            }
        }

        if platformPrefs.isEnabled(SearchProvider.kugou), kugouAuth.isLoggedIn {
            let accountID = kugouAuth.userId
            if let cached = SyncedPlaylistCache.shared.cachedPlaylists(source: .kugou, accountID: accountID) {
                loaded.append(contentsOf: cached.playlists)
                if BeansNetworkStatus.shared.isReachable,
                   let list = try? await KugouMusicAPI.shared.userPlaylists(), !list.isEmpty {
                    loaded = loaded.filter { $0.source != .kugou }
                    loaded.append(contentsOf: list)
                    SyncedPlaylistCache.shared.savePlaylists(list, source: .kugou, accountID: accountID)
                }
            } else if let list = try? await KugouMusicAPI.shared.userPlaylists(), !list.isEmpty {
                loaded.append(contentsOf: list)
                SyncedPlaylistCache.shared.savePlaylists(list, source: .kugou, accountID: accountID)
            }
        }

        var seen = Set<String>()
        sidebarRemotePlaylists = loaded.filter { seen.insert("\($0.source.rawValue)-\($0.id)").inserted }
    }

    private func iPadSidebarItem(_ tab: RootTab) -> some View {
        let isSelected = selection == tab
        return Button {
            guard selection != tab else { return }
            BeansHaptics.select()
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                selection = tab
            }
        } label: {
            HStack(spacing: 14) {
                if let assetName = tab.assetName(for: tabIconStyle) {
                    Image(assetName)
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 25, height: 25)
                } else {
                    Image(systemName: tab.icon(for: tabIconStyle))
                        .font(.system(size: 22, weight: .semibold))
                        .frame(width: 25, height: 25)
                }

                if tabLabelsVisible {
                    Text(LocalizedStringKey(tab.title))
                        .font(BeansFont.appFont(15, .semibold))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Color.beansAmber : Color.primary.opacity(0.72))
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .padding(.horizontal, 14)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? Color.beansAmber.opacity(0.14) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    guard tab == .discover else { return }
                    BeansHaptics.select()
                    showHomePlatformMenu = true
                }
        )
        .accessibilityLabel(LocalizedStringKey(tab.title))
    }

    /// 旧系统将页面、底部播放器和胶囊底栏放在同一个 ZStack 中，
    /// 让收缩、上划展开和页面切换共享同一套手势层级。
    private var legacyRootTabs: some View {
        ZStack(alignment: .bottom) {
            activeTabPage()

            legacyFloatingTabBar
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .animation(.easeInOut(duration: 0.25), value: selection)
        .animation(.easeInOut(duration: 0.25), value: player.currentSong?.identityKey)
    }

    @ViewBuilder
    private func activeTabPage(usesSharedRootBackdrop: Bool = false) -> some View {
        Group {
            switch selection {
            case .discover:
                DiscoverView()
            case .playlists:
                PlaylistSquareView()
            case .search:
                SearchView()
            case .library:
                LibraryView()
            case .profile:
                ProfileView()
            }
        }
        .environment(\.beansUsesSharedRootBackdrop, usesSharedRootBackdrop)
    }
}

private enum BeansNowPlayingPresentationMetrics {
    static let indicatorTopSpacing: CGFloat = 6
    static let indicatorWidth: CGFloat = 52
    static let indicatorHeight: CGFloat = 5
    static let indicatorHitWidth: CGFloat = 180
    static let indicatorHitHeight: CGFloat = 82
    static let dismissDistance: CGFloat = 110
    static let dismissPrediction: CGFloat = 190
    /// 旧系统的整屏手势仍然覆盖播放器，但只有从顶部区域开始的纵向拖动才关闭，
    /// 避免歌词滚动被误判为返回。
    static let verticalStartZone: CGFloat = 220
    static let dismissAnimation = Animation.spring(
        response: 0.52,
        dampingFraction: 0.90,
        blendDuration: 0.10
    )
}

struct BeansNowPlayingPresentation<Content: View>: View {
    @Binding var isPresented: Bool
    let usesSystemInteractiveDismissal: Bool
    let content: Content
    @ObservedObject private var appleLayout = AppleMusicLayoutStore.shared
    @State private var dragOffset: CGFloat = 0

    init(
        isPresented: Binding<Bool>,
        usesSystemInteractiveDismissal: Bool,
        @ViewBuilder content: () -> Content
    ) {
        _isPresented = isPresented
        self.usesSystemInteractiveDismissal = usesSystemInteractiveDismissal
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            let isPhone = proxy.size.width < 720
            let playerSurface = ZStack(alignment: .top) {
                content

                if isPhone {
                    dragIndicator(safeAreaTop: proxy.safeAreaInsets.top)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .offset(y: usesSystemInteractiveDismissal ? 0 : dragOffset)
            .contentShape(Rectangle())

            // iOS 26 uses the system's interactive transition; older systems
            // keep the compatible local drag gesture.
            if usesSystemInteractiveDismissal {
                playerSurface
            } else {
                playerSurface
                    .simultaneousGesture(dismissGesture)
            }
        }
        .onAppear { dragOffset = 0 }
    }

    @ViewBuilder
    private func dragIndicator(safeAreaTop: CGFloat) -> some View {
        let surface = ZStack(alignment: .top) {
            Color.clear
            Capsule()
                // Keep the indicator's hit area and gesture, but hide the visual
                // handle so the player uses a clean full-screen surface.
                .fill(.clear)
                .frame(
                    width: BeansNowPlayingPresentationMetrics.indicatorWidth,
                    height: BeansNowPlayingPresentationMetrics.indicatorHeight
                )
                .padding(.top, BeansNowPlayingPresentationMetrics.indicatorTopSpacing)
        }
        .frame(
            width: BeansNowPlayingPresentationMetrics.indicatorHitWidth,
            height: BeansNowPlayingPresentationMetrics.indicatorHitHeight
        )
        .modifier(AppleMusicLayoutTransform(entry: appleLayout.entry(for: .top)))
        .contentShape(Rectangle())
        .accessibilityLabel("下拉关闭播放页")

        surface
            .padding(.top, safeAreaTop)
            // The parent presentation owns the drag gesture. Keeping this
            // clear decoration out of hit testing prevents it from masking
            // controls that overlap its layout position.
            .allowsHitTesting(false)
    }

    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                let vertical = value.translation.height
                let horizontal = value.translation.width
                let isDownwardSwipe = vertical > 0 && vertical > abs(horizontal) * 1.25
                // 旧系统只响应顶部开始的明确下拉。播放器内禁用左侧右滑返回，
                // 避免进度条及其他横向控件触发播放器关闭。
                if value.startLocation.y <= BeansNowPlayingPresentationMetrics.verticalStartZone,
                   isDownwardSwipe {
                    dragOffset = max(vertical, 0)
                } else {
                    dragOffset = 0
                }
            }
            .onEnded { value in
                let horizontal = value.translation.width
                let vertical = value.translation.height
                let isTopSwipe = value.startLocation.y <= BeansNowPlayingPresentationMetrics.verticalStartZone
                    && vertical > 0
                    && vertical > abs(horizontal) * 1.25
                let translation = isTopSwipe ? max(vertical, 0) : 0
                let predictedVertical = value.predictedEndTranslation.height
                let prediction = isTopSwipe ? max(predictedVertical, 0) : 0
                if translation > BeansNowPlayingPresentationMetrics.dismissDistance
                    || prediction > BeansNowPlayingPresentationMetrics.dismissPrediction {
                    BeansHaptics.medium()
                    withAnimation(BeansNowPlayingPresentationMetrics.dismissAnimation) {
                        isPresented = false
                    }
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        dragOffset = 0
                    }
                }
            }
    }
}

struct PlatformPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let current: SearchProvider
    let providers: [SearchProvider]
    let onSelect: (SearchProvider) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("选择主页平台")
                .font(BeansFont.appFont(19, .bold))
                .foregroundStyle(Color.beansLabel)
            ForEach(providers) { provider in
                Button {
                    onSelect(provider)
                    dismiss()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: provider == current ? "checkmark.circle.fill" : provider.icon)
                            .foregroundStyle(provider == current ? Color.beansAmber : Color.beansComment)
                        Text(LocalizedStringKey(provider.rawValue))
                            .font(BeansFont.appFont(15, .medium))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .background(Color.clear)
        .modifier(PlatformPickerPresentation(providersCount: providers.count))
    }
}

private struct ClearSheetBackground: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationBackground(.clear)
        } else {
            content
        }
    }
}

/// iOS 26 液态玻璃底栏（系统 tabBar 已隐藏，TabView 只管内容与 selection）。
/// - 展开：上播放条（有歌时一整条）+ 下一体胶囊（主页/精选/歌单/我的/搜索同一胶囊，
///   选中红色、未选灰色细线条图标）。
/// - 收起：左圆（当前页图标，点按展开）+ 中间播放条胶囊 + 右圆搜索，三块完全分开、
///   间隔 10pt，封面不压左圆，搜索独立成圆。
/// 两态在同一个 GlassEffectContainer 里，用 glassEffectID 让一体胶囊形变成左圆、
/// 播放条保持同一块玻璃，自然过渡。材质是纯系统 glassEffect 液态玻璃，尺寸按系统原生 tab bar。
/// 滚动方向由 BeansTabBarMinimizeController 驱动：上滑收起、下滑/回顶展开、切页先展开。
@available(iOS 26.0, *)
private struct BeansLiquidBottomBar: View {
    let tabs: [RootTab]
    @Binding var selection: RootTab
    let labelsVisible: Bool
    let iconStyle: BeansTabIconStyle
    let searchTabVisible: Bool
    let hasSong: Bool
    @Binding var showPlayer: Bool
    let transitionNamespace: Namespace.ID
    var onHomeLongPress: (() -> Void)?

    @ObservedObject private var minimize = BeansTabBarMinimizeController.shared
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var glassNamespace
    @Namespace private var selectionNamespace

    /// 无歌时不收起（收起中间没有播放条会成空）。
    private var isExpanded: Bool { minimize.isExpanded || !hasSong }

    /// 原生细线条图标（非 filled），与系统 tab bar 一致。
    private func thinIcon(for tab: RootTab) -> String {
        switch tab {
        case .discover: return "house"
        case .playlists: return "square.grid.2x2"
        case .library: return "music.note.list"
        case .profile: return "person"
        case .search: return "magnifyingglass"
        }
    }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            if isExpanded {
                expandedBar
            } else {
                collapsedBar
            }
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: isExpanded)
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: hasSong)
    }

    // MARK: 展开态

    private var expandedBar: some View {
        VStack(spacing: 8) {
            if hasSong {
                playerPill(presentation: .accessory)
            }
            tabCapsule
        }
    }

    private var tabCapsule: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                tabItem(tab)
            }
        }
        .padding(4)
        .modifier(BeansLiquidSurface(shape: Capsule()))
        .glassEffectID("beans.tabbar", in: glassNamespace)
    }

    private func tabItem(_ tab: RootTab) -> some View {
        let isSelected = selection == tab
        return Button {
            guard selection != tab else { return }
            BeansHaptics.select()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                selection = tab
            }
        } label: {
            VStack(spacing: 3) {
                if let assetName = tab.assetName(for: iconStyle) {
                    Image(assetName)
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: thinIcon(for: tab))
                        .font(.system(size: 21, weight: .medium))
                }
                if labelsVisible {
                    Text(LocalizedStringKey(tab.title))
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isSelected ? Color.red : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: labelsVisible ? 54 : 48)
            .background {
                if isSelected {
                    Capsule(style: .continuous)
                        .fill(Color.red.opacity(colorScheme == .dark ? 0.22 : 0.12))
                        .matchedGeometryEffect(id: "beans.tabSelection", in: selectionNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                guard tab == .discover else { return }
                BeansHaptics.select()
                onHomeLongPress?()
            }
        )
        .accessibilityLabel(LocalizedStringKey(tab.title))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: 收起态

    private var collapsedBar: some View {
        HStack(spacing: 10) {
            circleButton(
                icon: thinIcon(for: selection),
                tint: Color.red,
                label: LocalizedStringKey(selection.title)
            ) {
                BeansHaptics.select()
                withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                    minimize.expand()
                }
            }
            .glassEffectID("beans.tabbar", in: glassNamespace)

            playerPill(presentation: .inlineAccessory)

            if searchTabVisible {
                circleButton(
                    icon: "magnifyingglass",
                    tint: selection == .search ? Color.red : Color.primary,
                    label: "搜索"
                ) {
                    BeansHaptics.select()
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                        selection = .search
                        minimize.expand()
                    }
                }
            }
        }
    }

    private func circleButton(
        icon: String,
        tint: Color,
        label: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 54, height: 54)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(BeansLiquidSurface(shape: Circle()))
        .accessibilityLabel(label)
    }

    /// 播放条：展开态一整条（封面/歌名/歌词/上一首/播放/下一首），
    /// 收起态中间胶囊（封面/歌名/歌手/播放键），点按开播放器。
    private func playerPill(presentation: MiniPlayerView.Presentation) -> some View {
        MiniPlayerView(
            showPlayer: $showPlayer,
            presentation: presentation,
            transitionNamespace: transitionNamespace
        )
        .frame(height: presentation == .inlineAccessory ? 54 : 52)
        .modifier(BeansLiquidSurface(shape: Capsule()))
        .glassEffectID("beans.player", in: glassNamespace)
    }
}

/// 底栏表面：纯系统 glassEffect 液态玻璃，只垫极淡 tint（≤0.08）保可读，
/// 不再垫 regularMaterial/背景色磨砂实底（那会成实白一坨、没液态感）。
/// 用户关掉液态玻璃时退回 ultraThinMaterial。
@available(iOS 26.0, *)
private struct BeansLiquidSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @AppStorage("beans.disableLiquidGlass") private var disableLiquidGlass = false
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let base = content
            .background {
                shape.fill((colorScheme == .dark ? Color.black : Color.white).opacity(0.06))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.12),
                            radius: 14, y: 5)
            }
            .overlay {
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
            }
        if disableLiquidGlass {
            base.background { shape.fill(.ultraThinMaterial) }
        } else {
            base.glassEffect(.regular.interactive(), in: shape)
        }
    }
}

private struct GlassTabBar: View {
    struct Item: Identifiable {
        let tab: RootTab
        let title: LocalizedStringKey
        let icon: String
        let assetName: String?
        var id: RootTab { tab }
    }

    let items: [Item]
    @Binding var selection: RootTab
    var labelsVisible: Bool
    var accentIsNativeClean: Bool
    var onHomeLongPress: (() -> Void)?
    var iconSize: CGFloat
    var isRoundedStyle: Bool
    var onSelect: (RootTab) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var dragX: CGFloat?
    @State private var isDragging = false

    private let innerInset: CGFloat = 4
    private let contentHeight: CGFloat = 56
    private let settle = Animation.spring(response: 0.35, dampingFraction: 0.82)

    var body: some View {
        GeometryReader { geo in
            let count = max(items.count, 1)
            let cellW = geo.size.width / CGFloat(count)
            let selectedIndex = items.firstIndex(where: { $0.tab == selection }) ?? 0
            let restX = cellW * (CGFloat(selectedIndex) + 0.5)
            let pillX = isDragging
                ? min(max(dragX ?? restX, cellW / 2), geo.size.width - cellW / 2)
                : restX

            ZStack(alignment: .leading) {
                selectionPill
                    .frame(width: cellW - 8, height: contentHeight)
                    .position(x: pillX, y: geo.size.height / 2)

                HStack(spacing: 0) {
                    ForEach(items) { item in
                        itemLabel(item)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(cellW: cellW, count: count))
        }
        .frame(height: contentHeight)
        .padding(innerInset)
        .background { Capsule().fill(.regularMaterial) }
        .overlay {
            Capsule()
                .strokeBorder(.white.opacity(colorScheme == .dark ? 0.08 : 0.22), lineWidth: 0.5)
        }
        .clipShape(Capsule())
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.10), radius: 12, y: 4)
        .padding(.horizontal, 12)
    }

    private func itemLabel(_ item: Item) -> some View {
        let isSelected = selection == item.tab
        return VStack(spacing: 3) {
            if let assetName = item.assetName {
                Image(assetName)
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
            } else if isSelected && !isRoundedStyle {
                Image(systemName: item.icon)
                    .font(.system(size: iconSize, weight: .semibold))
                    .symbolVariant(.fill)
            } else {
                Image(systemName: item.icon)
                    .font(.system(size: iconSize, weight: .medium))
            }
            if labelsVisible {
                Text(item.title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(isSelected
                         ? AnyShapeStyle(Color.beansAmber)
                         : AnyShapeStyle(Color.primary.opacity(0.8)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
            guard item.tab == .discover else { return }
            BeansHaptics.select()
            onHomeLongPress?()
        })
    }

    private var selectionPill: some View {
        Capsule(style: .continuous)
            .fill(colorScheme == .dark
                  ? Color.white.opacity(0.10)
                  : Color.black.opacity(0.075))
    }

    private func index(for x: CGFloat, cellW: CGFloat, count: Int) -> Int {
        min(max(Int(x / cellW), 0), count - 1)
    }

    private func dragGesture(cellW: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isDragging && abs(value.translation.width) < 8 { return }
                isDragging = true
                dragX = value.location.x
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                if tab != selection {
                    selection = tab
                    onSelect(tab)
                }
            }
            .onEnded { value in
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                withAnimation(settle) {
                    selection = tab
                    onSelect(tab)
                    dragX = nil
                }
                isDragging = false
            }
    }
}

private struct PlatformPickerPresentation: ViewModifier {
    let providersCount: Int

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .modifier(ClearSheetBackground())
                .presentationDetents([.height(CGFloat(116 + providersCount * 60))])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}

private struct VisualEffectBlur: UIViewRepresentable {
    var style: UIBlurEffect.Style

    func makeUIView(context: Context) -> UIVisualEffectView {
        UIVisualEffectView(effect: UIBlurEffect(style: style))
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        uiView.effect = UIBlurEffect(style: style)
    }
}

private struct UpdatePromptOverlay: View {
    let info: UpdateChecker.ReleaseInfo
    let onOpen: () -> Void
    let onRemindLater: () -> Void
    let onDismiss: () -> Void

    private var details: String {
        let body = info.body.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? "本次更新暂无详细说明。" : body
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.38)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("发现新版本")
                            .font(BeansFont.appFont(20, .bold))
                            .foregroundStyle(Color.beansLabel)
                        Text("Beans Music \(info.version)")
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.beansAmber)
                    }
                    Spacer(minLength: 8)
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.beansComment)
                            .frame(width: 30, height: 30)
                            .background(Color.beansGlassFill, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                }

                Divider()
                    .overlay(Color.beansComment.opacity(0.16))
                    .padding(.vertical, 14)

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("更新内容")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                        Text(details)
                            .font(BeansFont.appFont(13))
                            .foregroundStyle(Color.beansComment)
                            .fixedSize(horizontal: false, vertical: true)
                        if let imageURL = info.notesImageURL {
                            AsyncImage(url: imageURL) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFit()
                                } else if phase.error == nil {
                                    ProgressView().frame(maxWidth: .infinity, minHeight: 70)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)

                VStack(spacing: 10) {
                    Button(action: onOpen) {
                        Text("立即更新")
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(Color.beansAmber))
                    }
                    .buttonStyle(.plain)

                    Button("以后再说", action: onRemindLater)
                        .font(BeansFont.appFont(13, .semibold))
                        .foregroundStyle(Color.beansComment)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .buttonStyle(.plain)
                }
                .padding(.top, 18)
            }
            .padding(20)
            .frame(maxWidth: 360)
            .background {
                BeansGlass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .beansCardShadow(radius: 16, y: 8)
            .padding(.horizontal, 24)
        }
    }
}

// MARK: - 系统 TabBar 清透风格（实例级配置）
// 系统 TabView 创建之后，`UITabBar.appearance()` 全局代理对已存在的实例不再生效，
// 所以每个 tab 页面内放一个 TabBarAppearanceConfigurator，通过 tabBarController
// 拿到当前 UITabBar 实例，直接设置固定清透外观（全透明、无阴影）。

struct TabBarAppearanceConfigurator: UIViewControllerRepresentable {
    var hidesSystemTabBarOnLegacy = true
    var onHomeLongPress: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onHomeLongPress: onHomeLongPress)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        // 纯外观配置视图：禁止拦截触摸，避免透明全屏视图吃掉页面按钮点击
        controller.view.isUserInteractionEnabled = false
        DispatchQueue.main.async {
            Self.apply(
                from: controller,
                hidesSystemTabBarOnLegacy: hidesSystemTabBarOnLegacy,
                coordinator: context.coordinator
            )
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.onHomeLongPress = onHomeLongPress
        DispatchQueue.main.async {
            Self.apply(
                from: uiViewController,
                hidesSystemTabBarOnLegacy: hidesSystemTabBarOnLegacy,
                coordinator: context.coordinator
            )
        }
    }

    /// 固定清透风格：全透明背景、无阴影；选中态用主题色，
    /// 材质与模糊完全交给系统对底层页面内容的渲染，不再支持手动调节透明度
    private static func apply(
        from controller: UIViewController,
        hidesSystemTabBarOnLegacy: Bool,
        coordinator: Coordinator
    ) {
        guard let tabBar = controller.tabBarController?.tabBar else { return }
        installHomeLongPress(on: tabBar, coordinator: coordinator)
        if #available(iOS 26, *) {
            // 系统 tabBar 隐藏，底栏由 RootView 的液态玻璃自绘栏接管
            // （展开一体、收起左圆+播放条+右圆搜索，系统栏做不到）。
            // iPad 横屏走侧边栏、没有 TabView，这里拿不到 tabBar 不受影响。
            tabBar.isHidden = true
            return
        } else if hidesSystemTabBarOnLegacy {
            tabBar.isHidden = true
            tabBar.isTranslucent = true
            return
        } else {
            tabBar.isHidden = false
        }
        let appearance = UITabBarAppearance()
        appearance.configureWithTransparentBackground()
        // 超薄材质模糊：与迷你播放器一致的清透玻璃透明度
        appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
        tabBar.tintColor = UIColor.beansAmber
        tabBar.isTranslucent = true
    }

    private static func installHomeLongPress(on tabBar: UITabBar, coordinator: Coordinator) {
        let controls = tabBar.subviews
            .flatMap { descendants(of: $0) }
            .compactMap { $0 as? UIControl }
            .filter { !$0.isHidden && $0.alpha > 0 && $0.bounds.width > 0 }
            .sorted { $0.frame.minX < $1.frame.minX }
        guard let homeButton = controls.first else { return }
        guard homeButton.gestureRecognizers?.contains(where: { $0.name == Coordinator.gestureName }) != true else { return }

        let gesture = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleHomeLongPress(_:)))
        gesture.name = Coordinator.gestureName
        gesture.minimumPressDuration = 0.45
        gesture.cancelsTouchesInView = true
        homeButton.addGestureRecognizer(gesture)
    }

    private static func descendants(of view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    final class Coordinator: NSObject {
        static let gestureName = "beans.homePlatformLongPress"
        var onHomeLongPress: (() -> Void)?

        init(onHomeLongPress: (() -> Void)?) {
            self.onHomeLongPress = onHomeLongPress
        }

        @objc func handleHomeLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began else { return }
            BeansHaptics.select()
            onHomeLongPress?()
        }
    }
}
