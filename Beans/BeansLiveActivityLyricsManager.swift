import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

/// 灵动岛歌词开关 key，设置页与管理器共用（沿用旧 key，老用户开关状态不丢）。
enum BeansLiveActivityLyricsKey {
    static let liveActivity = "beans.floatingLyrics.liveActivity.enabled"
}

/// 灵动岛 / 锁屏实时活动歌词协调器：跟随 PlayerManager 的当前歌曲/进度，
/// 仅在歌词行/切歌/播放状态/封面色变化时 update，不逐秒刷新。
/// 开关默认关闭，关闭时不启动定时器、不占用 ActivityKit 预算。
@MainActor
final class BeansLiveActivityLyricsManager {
    static let shared = BeansLiveActivityLyricsManager()

    private weak var player: PlayerManager?
    private var timer: Timer?

    // 当前歌曲的歌词与封面主色（切歌时重新加载）
    private var lyrics: [LyricLine] = []
    private var lyricsSongKey: String?
    private var loadingLyricsSongKey: String?
    private var coverSongKey: String?
    private var coverTone: RGBColor?
    private var lastLineIndex = -2
    private var lastLiveSignature = ""

    // 灵动岛（iOS 16.2+ 控制器以 AnyObject 持有，避免低版本类型引用）
    private var liveController: AnyObject?

    private init() {}

    private var liveActivityEnabled: Bool {
        UserDefaults.standard.bool(forKey: BeansLiveActivityLyricsKey.liveActivity)
    }

    // MARK: - 生命周期

    func configure(player: PlayerManager) {
        self.player = player
        refreshSettings()
    }

    /// 设置开关变化后调用：开则同步，关则立即结束实时活动。
    func refreshSettings() {
        if liveActivityEnabled {
            startTimer()
            tick()
        } else {
            endLiveActivity()
            stopTimer()
        }
    }

    // MARK: - 定时同步

    private func startTimer() {
        guard timer == nil else { return }
        // 4 次/秒只做轻量轮询，灵动岛仅在歌词行/歌曲/播放状态变化时才 update。
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard liveActivityEnabled else { return }
        guard let player, let song = player.currentSong else {
            endLiveActivity()
            return
        }

        if lyricsSongKey != song.identityKey {
            lyricsSongKey = song.identityKey
            lyrics = []
            lastLineIndex = -2
            lastLiveSignature = ""
            loadLyrics(for: song)
            loadCoverTone(for: song)
        }

        let progress = LyricTiming.effectiveProgress(player.lyricProgress)
        let lineIndex = currentLineIndex(at: progress)
        lastLineIndex = lineIndex

        let signature = "\(song.identityKey)|\(lineIndex)|\(player.isPlaying)|\(coverTone != nil)"
        if signature != lastLiveSignature {
            lastLiveSignature = signature
            syncLiveActivity(song: song, lineIndex: lineIndex)
        }
    }

    private func currentLineIndex(at progress: Double) -> Int {
        guard !lyrics.isEmpty else { return -1 }
        var low = 0
        var high = lyrics.count - 1
        var answer = -1
        while low <= high {
            let middle = (low + high) / 2
            if lyrics[middle].time <= progress {
                answer = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return answer
    }

    /// 当前行与下一行（跳过空行）；无歌词时返回 nil，由调用方显示歌名-歌手。
    private func displayLines(lineIndex: Int) -> (current: LyricLine?, next: LyricLine?) {
        guard lineIndex >= 0, lyrics.indices.contains(lineIndex) else {
            return (nil, lyrics.first(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }))
        }
        var current: LyricLine? = lyrics[lineIndex]
        if current?.text.trimmingCharacters(in: .whitespaces).isEmpty == true {
            current = nil
        }
        var next: LyricLine?
        var index = lineIndex + 1
        while index < lyrics.count {
            if !lyrics[index].text.trimmingCharacters(in: .whitespaces).isEmpty {
                next = lyrics[index]
                break
            }
            index += 1
        }
        return (current, next)
    }

    // MARK: - 歌词加载（复用播放页同一套接口与缓存）

    private func loadLyrics(for song: Song) {
        guard loadingLyricsSongKey != song.identityKey else { return }
        loadingLyricsSongKey = song.identityKey
        let identity = song.identityKey
        Task { [weak self] in
            let cacheKey: String
            if song.source == .kugou {
                cacheKey = "kugou:\(song.kugouHash ?? song.identityKey)"
            } else if song.source == .qq {
                cacheKey = "qq:\(song.qqMid ?? song.identityKey)"
            } else if song.source == .kuwo || song.source == .migu {
                cacheKey = "\(song.source.rawValue):\(song.id)"
            } else {
                cacheKey = "netease:\(song.id)"
            }
            var parsed: [LyricLine] = []
            if let cached = LyricsCache.shared.value(for: cacheKey) {
                parsed = LyricParser.parse(
                    cached.lyric,
                    translationRaw: cached.translation,
                    wordRaw: cached.wordTiming,
                    wordFormat: cached.wordFormat
                )
            }
            if song.source == .kugou, let hash = song.kugouHash {
                let payload = await KugouMusicAPI.shared.lyricPayload(
                    hash: hash,
                    duration: song.duration,
                    keyword: "\(song.name) \(song.artists)"
                )
                let fresh = LyricParser.parse(payload.lrc, wordRaw: payload.krc, wordFormat: .kugouKRC)
                if !fresh.isEmpty { parsed = fresh }
                LyricsCache.shared.save(lyric: payload.lrc, translation: nil, wordTiming: payload.krc, wordFormat: .kugouKRC, for: cacheKey)
            } else if song.source == .qq, let mid = song.qqMid {
                if let payload = try? await QQMusicAPI.shared.lyricPayload(songmid: mid) {
                    let fresh = LyricParser.parse(payload.lrc ?? "", wordRaw: payload.qrc, wordFormat: .qqQRC)
                    if !fresh.isEmpty { parsed = fresh }
                    LyricsCache.shared.save(lyric: payload.lrc ?? "", translation: nil, wordTiming: payload.qrc, wordFormat: .qqQRC, for: cacheKey)
                }
            } else if song.source == .kuwo || song.source == .migu {
                if let lrc = try? await AdditionalCatalogSearchAPI.lyric(for: song), !lrc.isEmpty {
                    let fresh = LyricParser.parse(lrc)
                    if !fresh.isEmpty { parsed = fresh }
                    LyricsCache.shared.save(lyric: lrc, translation: nil, for: cacheKey)
                }
            } else if let (lrc, tlyric, yrc) = try? await NetEaseAPI.shared.lyricWithTranslation(id: song.id) {
                let fresh = LyricParser.parse(lrc ?? "", translationRaw: tlyric, wordRaw: yrc, wordFormat: .neteaseYRC)
                if !fresh.isEmpty { parsed = fresh }
                if let lrc, !lrc.isEmpty {
                    LyricsCache.shared.save(lyric: lrc, translation: tlyric, wordTiming: yrc, wordFormat: .neteaseYRC, for: cacheKey)
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.loadingLyricsSongKey == identity {
                    self.loadingLyricsSongKey = nil
                }
                guard self.lyricsSongKey == identity else { return }
                self.lyrics = parsed
                self.lastLineIndex = -2
                self.lastLiveSignature = ""
                self.tick()
            }
        }
    }

    /// 封面主色（灵动岛背景色调）：复用封面色缓存，不下载封面图。
    private func loadCoverTone(for song: Song) {
        coverSongKey = song.identityKey
        coverTone = nil
        let identity = song.identityKey
        Task { [weak self] in
            let tone = await BeansCoverToneLoader.tone(for: song.coverURL)
            await MainActor.run { [weak self] in
                guard let self, self.coverSongKey == identity else { return }
                self.coverTone = tone
                self.lastLiveSignature = ""
                self.tick()
            }
        }
    }

    // MARK: - 灵动岛 / 锁屏实时活动

    private func syncLiveActivity(song: Song, lineIndex: Int) {
        guard #available(iOS 16.2, *), let player else { return }
        let lines = displayLines(lineIndex: lineIndex)
        let currentText = lines.current?.text.trimmingCharacters(in: .whitespaces) ?? ""
        let duration = max(player.duration, song.duration)
        let now = Date()
        let state = BeansLyricsActivityAttributes.ContentState(
            title: song.name,
            artist: song.artists,
            currentLine: currentText.isEmpty ? "\(song.name) - \(song.artists)" : currentText,
            nextLine: lines.next?.text.trimmingCharacters(in: .whitespaces) ?? "",
            isPlaying: player.isPlaying,
            progress: player.progress,
            duration: duration,
            playbackStartDate: player.isPlaying ? now.addingTimeInterval(-player.progress) : nil,
            playbackEndDate: player.isPlaying && duration > 0
                ? now.addingTimeInterval(duration - player.progress)
                : nil,
            tintRed: coverTone?.r ?? 0.16,
            tintGreen: coverTone?.g ?? 0.16,
            tintBlue: coverTone?.b ?? 0.18
        )
        let controller: BeansLiveActivityController
        if let existing = liveController as? BeansLiveActivityController {
            controller = existing
        } else {
            controller = BeansLiveActivityController()
            liveController = controller
        }
        controller.sync(songKey: song.identityKey, state: state)
    }

    private func endLiveActivity() {
        guard #available(iOS 16.2, *) else { return }
        (liveController as? BeansLiveActivityController)?.end()
        lastLiveSignature = ""
    }
}

// MARK: - Live Activity 控制器（iOS 16.2+）

@available(iOS 16.2, *)
@MainActor
private final class BeansLiveActivityController {
    private var activity: Activity<BeansLyricsActivityAttributes>?
    private var songKey: String?

    func sync(songKey: String, state: BeansLyricsActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let activity, self.songKey == songKey {
            // 仅歌词行/歌曲/播放状态变化时走到这里，不逐秒刷新。
            Task {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
            return
        }
        end()
        self.songKey = songKey
        let attributes = BeansLyricsActivityAttributes(songKey: songKey)
        activity = try? Activity.request(
            attributes: attributes,
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil
        )
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        songKey = nil
        Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
