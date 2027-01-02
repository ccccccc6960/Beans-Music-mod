import AVFoundation
import AVKit
import CoreMedia
import UIKit
#if canImport(ActivityKit)
import ActivityKit
#endif

/// 悬浮窗歌词（画中画）与灵动岛歌词的开关 key，设置页与管理器共用。
enum BeansFloatingLyricsKeys {
    static let pictureInPicture = "beans.floatingLyrics.pip.enabled"
    static let liveActivity = "beans.floatingLyrics.liveActivity.enabled"
}

/// 悬浮歌词协调器：跟随 PlayerManager 的当前歌曲/进度，
/// 驱动画中画悬浮窗与灵动岛实时活动。两个开关默认关闭，
/// 关闭时不启动定时器、不渲染、不占用 ActivityKit 预算。
@MainActor
final class BeansFloatingLyricsManager: NSObject, ObservableObject {
    static let shared = BeansFloatingLyricsManager()

    @Published private(set) var isPictureInPictureActive = false

    private weak var player: PlayerManager?
    private var timer: Timer?
    private var observersInstalled = false

    // 当前歌曲的歌词与封面（切歌时重新加载）
    private var lyrics: [LyricLine] = []
    private var lyricsSongKey: String?
    private var loadingLyricsSongKey: String?
    private var coverImage: UIImage?
    private var coverSongKey: String?
    private var coverTone: RGBColor?
    private var lastLineIndex = -2
    private var lastSignature = ""
    private var lastLiveSignature = ""

    // 画中画
    private var pipController: AVPictureInPictureController?
    private var displayLayer: AVSampleBufferDisplayLayer?
    private var hostView: UIView?

    // 灵动岛（iOS 16.2+ 控制器以 AnyObject 持有，避免低版本类型引用）
    private var liveController: AnyObject?

    private override init() { super.init() }

    private var pipEnabled: Bool {
        UserDefaults.standard.bool(forKey: BeansFloatingLyricsKeys.pictureInPicture)
    }

    private var liveActivityEnabled: Bool {
        UserDefaults.standard.bool(forKey: BeansFloatingLyricsKeys.liveActivity)
    }

    // MARK: - 生命周期

    func configure(player: PlayerManager) {
        self.player = player
        if !observersInstalled {
            observersInstalled = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(appDidEnterBackground),
                name: UIApplication.didEnterBackgroundNotification,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(appWillEnterForeground),
                name: UIApplication.willEnterForegroundNotification,
                object: nil
            )
        }
        refreshSettings()
    }

    /// 设置开关变化后调用：开则准备并同步，关则立即停 PiP / 结束实时活动。
    func refreshSettings() {
        if pipEnabled {
            preparePictureInPicture()
        } else {
            stopPictureInPicture()
        }
        if !liveActivityEnabled {
            endLiveActivity()
        }
        if pipEnabled || liveActivityEnabled {
            startTimer()
            tick()
        } else {
            stopTimer()
        }
    }

    @objc private func appDidEnterBackground() {
        guard pipEnabled, let player, player.currentSong != nil, player.isPlaying else { return }
        preparePictureInPicture()
        renderFrameIfNeeded(force: true)
        // 给系统自动画中画（canStartPictureInPictureAutomaticallyFromInline）先行，
        // 未启动时再显式启动兜底。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.pipEnabled,
                  let controller = self.pipController,
                  !controller.isPictureInPictureActive,
                  self.player?.isPlaying == true else { return }
            controller.startPictureInPicture()
        }
    }

    @objc private func appWillEnterForeground() {
        // 回到前台收起悬浮窗，歌词回到播放页内显示。
        stopPictureInPicture()
    }

    // MARK: - 定时同步

    private func startTimer() {
        guard timer == nil else { return }
        // 4 次/秒只做轻量轮询：PiP 激活时渲染帧（逐字高亮），
        // 灵动岛仅在歌词行/歌曲/播放状态变化时才 update。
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
        guard pipEnabled || liveActivityEnabled else { return }
        guard let player, let song = player.currentSong else {
            endLiveActivity()
            if isPictureInPictureActive { stopPictureInPicture() }
            return
        }

        if lyricsSongKey != song.identityKey {
            lyricsSongKey = song.identityKey
            lyrics = []
            lastLineIndex = -2
            lastSignature = ""
            lastLiveSignature = ""
            loadLyrics(for: song)
            loadCover(for: song)
        }

        let progress = LyricTiming.effectiveProgress(player.lyricProgress)
        let lineIndex = currentLineIndex(at: progress)
        let lineChanged = lineIndex != lastLineIndex
        lastLineIndex = lineIndex

        let signature = "\(song.identityKey)|\(lineIndex)|\(player.isPlaying)|\(coverTone != nil)"
        if pipEnabled {
            if isPictureInPictureActive || lineChanged || signature != lastSignature {
                renderFrameIfNeeded(force: lineChanged || signature != lastSignature)
            }
        }
        lastSignature = signature

        if liveActivityEnabled, signature != lastLiveSignature {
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

    /// 当前行已唱比例（0~1）：有逐字时间轴按字算，否则按行时长估算。
    private func sungFraction(line: LyricLine?, next: LyricLine?, progress: Double) -> Double {
        guard let line else { return 0 }
        if let words = line.words, !words.isEmpty {
            let total = words.reduce(0) { $0 + $1.duration }
            guard total > 0 else { return 0 }
            var sung = 0.0
            for word in words {
                if progress >= word.start + word.duration {
                    sung += word.duration
                } else if progress > word.start {
                    sung += progress - word.start
                }
            }
            return min(max(sung / total, 0), 1)
        }
        let end = next?.time ?? (line.time + 4)
        guard end > line.time else { return 1 }
        return min(max((progress - line.time) / (end - line.time), 0), 1)
    }

    // MARK: - 歌词与封面加载（复用播放页同一套接口与缓存）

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
                self.lastSignature = ""
                self.lastLiveSignature = ""
                self.tick()
            }
        }
    }

    private func loadCover(for song: Song) {
        coverSongKey = song.identityKey
        coverImage = BeansCoverImageStore.cachedImage(for: song.coverURL)
        coverTone = nil
        let identity = song.identityKey
        Task { [weak self] in
            let tone = await BeansCoverToneLoader.tone(for: song.coverURL)
            var image = await MainActor.run { BeansCoverImageStore.cachedImage(for: song.coverURL) }
            if image == nil, let url = song.coverURL, !url.isFileURL,
               let data = try? await URLSession.shared.data(from: url).0 {
                image = UIImage(data: data)
            }
            await MainActor.run { [weak self] in
                guard let self, self.coverSongKey == identity else { return }
                if let image { self.coverImage = image }
                self.coverTone = tone
                self.lastSignature = ""
                self.lastLiveSignature = ""
                self.tick()
            }
        }
    }

    // MARK: - 画中画悬浮窗

    /// 手动开启悬浮窗（设置页按钮调用）。
    func startPictureInPictureManually() {
        guard let player, player.currentSong != nil else { return }
        preparePictureInPicture()
        renderFrameIfNeeded(force: true)
        pipController?.startPictureInPicture()
    }

    func stopPictureInPicture() {
        if pipController?.isPictureInPictureActive == true {
            pipController?.stopPictureInPicture()
        }
        isPictureInPictureActive = false
    }

    private func preparePictureInPicture() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        if displayLayer == nil {
            let layer = AVSampleBufferDisplayLayer()
            layer.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
            layer.videoGravity = .resizeAspectFill
            layer.backgroundColor = UIColor.black.cgColor
            layer.opacity = 0.01
            var timebase: CMTimebase?
            let hostClock = CMClockGetHostTimeClock()
            if CMTimebaseCreateWithMasterClock(
                allocator: kCFAllocatorDefault,
                masterClock: hostClock,
                timebaseOut: &timebase
            ) == noErr, let timebase {
                CMTimebaseSetAnchorTime(timebase, timebaseTime: CMClockGetTime(hostClock), immediateMasterTime: CMClockGetTime(hostClock))
                CMTimebaseSetRate(timebase, rate: 1)
                layer.controlTimebase = timebase
            }
            displayLayer = layer
        }
        attachHostViewIfNeeded()
        if pipController == nil, let displayLayer {
            let source = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: displayLayer,
                playbackDelegate: self
            )
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            controller.requiresLinearPlayback = false
            pipController = controller
        }
        pipController?.canStartPictureInPictureAutomaticallyFromInline = pipEnabled
    }

    /// PiP 的 sample buffer layer 需要挂在窗口层级里；
    /// 用一个几乎透明、不响应触摸的小宿主视图承载，界面上不可见。
    private func attachHostViewIfNeeded() {
        guard let displayLayer else { return }
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        guard let window else { return }
        if hostView == nil {
            let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
            host.isUserInteractionEnabled = false
            host.backgroundColor = .clear
            host.alpha = 0.01
            host.clipsToBounds = true
            hostView = host
        }
        guard let hostView else { return }
        if hostView.superview !== window {
            hostView.removeFromSuperview()
            window.addSubview(hostView)
        }
        hostView.frame = CGRect(
            x: window.bounds.width - 324,
            y: window.bounds.height - 184,
            width: 320,
            height: 180
        )
        if displayLayer.superlayer !== hostView.layer {
            displayLayer.removeFromSuperlayer()
            hostView.layer.addSublayer(displayLayer)
        }
    }

    private func renderFrameIfNeeded(force: Bool) {
        guard pipEnabled, let player, let song = player.currentSong else { return }
        preparePictureInPicture()
        guard let displayLayer else { return }
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        let progress = LyricTiming.effectiveProgress(player.lyricProgress)
        let lineIndex = currentLineIndex(at: progress)
        let lines = displayLines(lineIndex: lineIndex)
        let image = renderLyricImage(
            song: song,
            currentLine: lines.current,
            nextLine: lines.next,
            fraction: sungFraction(line: lines.current, next: lines.next, progress: progress),
            isPlaying: player.isPlaying,
            progress: player.progress,
            duration: max(player.duration, song.duration)
        )
        guard let sampleBuffer = makeSampleBuffer(from: image) else { return }
        displayLayer.enqueue(sampleBuffer)
    }

    private func renderLyricImage(
        song: Song,
        currentLine: LyricLine?,
        nextLine: LyricLine?,
        fraction: Double,
        isPlaying: Bool,
        progress: Double,
        duration: Double
    ) -> UIImage {
        let size = CGSize(width: 640, height: 360)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            let cg = context.cgContext
            // 封面主色暗化渐变背景，无封面色时深灰兜底。
            let tone = coverTone?.withLightness(0.22) ?? RGBColor(r: 0.12, g: 0.12, b: 0.14)
            let deep = coverTone?.withLightness(0.08) ?? RGBColor(r: 0.04, g: 0.04, b: 0.05)
            let colors = [tone.uiColor.cgColor, deep.uiColor.cgColor] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0, 1]
            ) {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            }

            // 顶部：封面 + 歌名/歌手
            let coverRect = CGRect(x: 28, y: 24, width: 64, height: 64)
            if let coverImage {
                cg.saveGState()
                UIBezierPath(roundedRect: coverRect, cornerRadius: 12).addClip()
                coverImage.draw(in: coverRect)
                cg.restoreGState()
            } else {
                UIColor.white.withAlphaComponent(0.14).setFill()
                UIBezierPath(roundedRect: coverRect, cornerRadius: 12).fill()
            }
            let titleStyle = NSMutableParagraphStyle()
            titleStyle.lineBreakMode = .byTruncatingTail
            (song.name as NSString).draw(
                in: CGRect(x: 108, y: 30, width: size.width - 108 - 110, height: 30),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 24, weight: .semibold),
                    .foregroundColor: UIColor.white,
                    .paragraphStyle: titleStyle
                ]
            )
            (song.artists as NSString).draw(
                in: CGRect(x: 108, y: 62, width: size.width - 108 - 110, height: 24),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 18),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.65),
                    .paragraphStyle: titleStyle
                ]
            )
            if !isPlaying {
                let badge = "已暂停" as NSString
                let badgeFont = UIFont.systemFont(ofSize: 17, weight: .medium)
                let badgeSize = badge.size(withAttributes: [.font: badgeFont])
                let badgeRect = CGRect(
                    x: size.width - 28 - badgeSize.width - 24,
                    y: 30,
                    width: badgeSize.width + 24,
                    height: 34
                )
                UIColor.white.withAlphaComponent(0.18).setFill()
                UIBezierPath(roundedRect: badgeRect, cornerRadius: 17).fill()
                badge.draw(
                    at: CGPoint(x: badgeRect.minX + 12, y: badgeRect.minY + 6),
                    withAttributes: [.font: badgeFont, .foregroundColor: UIColor.white]
                )
            }

            // 中部：当前行大字（逐字/逐行高亮）+ 下一行小字
            let currentText = currentLine?.text.trimmingCharacters(in: .whitespaces)
            let displayCurrent = (currentText?.isEmpty == false)
                ? currentText!
                : "\(song.name) - \(song.artists)"
            let lyricRect = CGRect(x: 36, y: 122, width: size.width - 72, height: 96)
            var fontSize: CGFloat = 42
            var lyricFont = UIFont.systemFont(ofSize: fontSize, weight: .bold)
            while fontSize > 25,
                  (displayCurrent as NSString).size(withAttributes: [.font: lyricFont]).width > lyricRect.width {
                fontSize -= 2
                lyricFont = UIFont.systemFont(ofSize: fontSize, weight: .bold)
            }
            let centerStyle = NSMutableParagraphStyle()
            centerStyle.alignment = .center
            centerStyle.lineBreakMode = .byTruncatingTail
            let textWidth = min(
                (displayCurrent as NSString).size(withAttributes: [.font: lyricFont]).width,
                lyricRect.width
            )
            let textX = lyricRect.minX + (lyricRect.width - textWidth) / 2
            let textRect = CGRect(x: textX, y: lyricRect.minY, width: textWidth, height: 58)
            (displayCurrent as NSString).draw(
                in: textRect,
                withAttributes: [
                    .font: lyricFont,
                    .foregroundColor: UIColor.white.withAlphaComponent(0.42),
                    .paragraphStyle: centerStyle
                ]
            )
            if fraction > 0 {
                cg.saveGState()
                cg.clip(to: CGRect(
                    x: textRect.minX,
                    y: textRect.minY,
                    width: textRect.width * CGFloat(min(max(fraction, 0), 1)),
                    height: textRect.height
                ))
                (displayCurrent as NSString).draw(
                    in: textRect,
                    withAttributes: [
                        .font: lyricFont,
                        .foregroundColor: UIColor(red: 1.0, green: 0.78, blue: 0.32, alpha: 1),
                        .paragraphStyle: centerStyle
                    ]
                )
                cg.restoreGState()
            }
            if let nextText = nextLine?.text.trimmingCharacters(in: .whitespaces), !nextText.isEmpty {
                (nextText as NSString).draw(
                    in: CGRect(x: 36, y: 196, width: size.width - 72, height: 34),
                    withAttributes: [
                        .font: UIFont.systemFont(ofSize: 23),
                        .foregroundColor: UIColor.white.withAlphaComponent(0.55),
                        .paragraphStyle: centerStyle
                    ]
                )
            }

            // 底部：进度条与时间
            let barRect = CGRect(x: 36, y: 308, width: size.width - 72, height: 6)
            UIColor.white.withAlphaComponent(0.22).setFill()
            UIBezierPath(roundedRect: barRect, cornerRadius: 3).fill()
            let played = duration > 0 ? min(max(progress / duration, 0), 1) : 0
            if played > 0 {
                UIColor.white.withAlphaComponent(0.9).setFill()
                UIBezierPath(
                    roundedRect: CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width * CGFloat(played), height: 6),
                    cornerRadius: 3
                ).fill()
            }
            let timeFont = UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .regular)
            (Self.timeString(progress) as NSString).draw(
                at: CGPoint(x: 36, y: 322),
                withAttributes: [.font: timeFont, .foregroundColor: UIColor.white.withAlphaComponent(0.6)]
            )
            let durationText = Self.timeString(duration) as NSString
            let durationWidth = durationText.size(withAttributes: [.font: timeFont]).width
            durationText.draw(
                at: CGPoint(x: size.width - 36 - durationWidth, y: 322),
                withAttributes: [.font: timeFont, .foregroundColor: UIColor.white.withAlphaComponent(0.6)]
            )
        }
    }

    private static func timeString(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func makeSampleBuffer(from image: UIImage) -> CMSampleBuffer? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        ) == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer),
              let context = CGContext(
                data: baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        ) == noErr, let formatDescription else { return nil }

        let presentationTime: CMTime
        if let timebase = displayLayer?.controlTimebase {
            presentationTime = CMTimebaseGetTime(timebase)
        } else {
            presentationTime = CMClockGetTime(CMClockGetHostTimeClock())
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 4),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let attachment = unsafeBitCast(
                CFArrayGetValueAtIndex(attachments, 0),
                to: CFMutableDictionary.self
            )
            CFDictionarySetValue(
                attachment,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sampleBuffer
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

// MARK: - AVPictureInPictureControllerDelegate

extension BeansFloatingLyricsManager: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        renderFrameIfNeeded(force: true)
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isPictureInPictureActive = true
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isPictureInPictureActive = false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        isPictureInPictureActive = false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension BeansFloatingLyricsManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        let duration = max(player?.duration ?? 0, player?.currentSong?.duration ?? 0)
        guard duration > 0 else {
            return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
        }
        return CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: duration, preferredTimescale: 600)
        )
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        !(player?.isPlaying ?? false)
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        renderFrameIfNeeded(force: true)
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        guard let player, player.isPlaying != playing else { return }
        player.togglePlayPause()
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        if let player {
            player.seek(to: player.progress + skipInterval.seconds)
        }
        completionHandler()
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
