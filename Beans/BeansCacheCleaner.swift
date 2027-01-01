import Foundation

/// 设置页「缓存清理」：按类别真实统计本机缓存占用并逐类清理。
enum BeansCacheCategory: String, CaseIterable, Identifiable {
    case cover, lockScreen, homeDetail, lyrics, network, videoDanmaku, logs
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cover: return "封面与图片"
        case .lockScreen: return "锁屏沉浸素材"
        case .homeDetail: return "首页与详情数据"
        case .lyrics: return "歌词"
        case .network: return "网络响应"
        case .videoDanmaku: return "视频与弹幕资源"
        case .logs: return "诊断日志"
        }
    }
}

struct BeansCacheUsage {
    var bytes: Int64 = 0
    var memoryBytes: Int64?
}

enum BeansCacheCleaner {
    private static var fm: FileManager { .default }
    private static func dir(_ d: FileManager.SearchPathDirectory) -> URL {
        fm.urls(for: d, in: .userDomainMask)[0]
    }
    private static func size(of url: URL) -> Int64 {
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else {
            return Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
        var total: Int64 = 0
        for case let f as URL in en {
            let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }
    private static func defaultsSize(keys: [String] = [], prefixes: [String] = []) -> Int64 {
        let d = UserDefaults.standard
        var total: Int64 = 0
        for k in d.dictionaryRepresentation().keys where keys.contains(k) || prefixes.contains(where: { k.hasPrefix($0) }) {
            if let data = d.data(forKey: k) { total += Int64(data.count) }
            else if let s = d.string(forKey: k) { total += Int64(s.utf8.count) }
        }
        return total
    }
    private static func removeDefaults(keys: [String] = [], prefixes: [String] = []) {
        let d = UserDefaults.standard
        for k in d.dictionaryRepresentation().keys where keys.contains(k) || prefixes.contains(where: { k.hasPrefix($0) }) {
            d.removeObject(forKey: k)
        }
    }
    private static var coverDirs: [URL] {
        [dir(.cachesDirectory).appendingPathComponent("BeansCoverImageFiles", isDirectory: true),
         dir(.cachesDirectory).appendingPathComponent("BeansCoverImageCache", isDirectory: true)]
    }
    private static var lockDirs: [URL] {
        [dir(.documentDirectory).appendingPathComponent("BeansLyricBackground", isDirectory: true)]
    }
    private static var videoURLs: [URL] {
        var urls: [URL] = []
        for base in [dir(.cachesDirectory), fm.temporaryDirectory] {
            for name in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] {
                let lower = name.lowercased()
                if ["video", "danmaku", "bilibili", "bili", "弹幕"].contains(where: { lower.contains($0) }) {
                    urls.append(base.appendingPathComponent(name))
                }
            }
        }
        return urls
    }
    private static let homeKeys = ["beans.discover.cache.v2", "beans.detailSongsCache.v1",
        "beans.artistHomeCache.v1", "beans.syncedPlaylistCache.playlists.v1",
        "beans.syncedPlaylistCache.songs.v1", "beans.thirdPartyPlaybackURLCache.v1"]

    static func usage() -> [BeansCacheCategory: BeansCacheUsage] {
        var r: [BeansCacheCategory: BeansCacheUsage] = [:]
        r[.cover] = BeansCacheUsage(bytes: coverDirs.reduce(0) { $0 + size(of: $1) },
            memoryBytes: Int64(BeansCoverImageStore.session.configuration.urlCache?.currentMemoryUsage ?? 0))
        r[.lockScreen] = BeansCacheUsage(bytes: lockDirs.reduce(0) { $0 + size(of: $1) })
        r[.homeDetail] = BeansCacheUsage(bytes: defaultsSize(keys: homeKeys, prefixes: ["beans.playlistSquare.cache."]))
        r[.lyrics] = BeansCacheUsage(bytes: defaultsSize(prefixes: ["beans.lyrics.cache.v1."]))
        r[.network] = BeansCacheUsage(bytes: Int64(URLCache.shared.currentDiskUsage),
            memoryBytes: Int64(URLCache.shared.currentMemoryUsage))
        r[.videoDanmaku] = BeansCacheUsage(bytes: videoURLs.reduce(0) { $0 + size(of: $1) })
        r[.logs] = BeansCacheUsage(bytes: size(of: dir(.documentDirectory).appendingPathComponent("BeansLogs", isDirectory: true)))
        return r
    }

    static func clear(_ category: BeansCacheCategory, completion: @escaping () -> Void) {
        DispatchQueue.global(qos: .utility).async {
            switch category {
            case .cover:
                let sem = DispatchSemaphore(value: 0)
                BeansCoverImageStore.clearCache { _ in sem.signal() }
                _ = sem.wait(timeout: .now() + 30)
                coverDirs.forEach { try? fm.removeItem(at: $0) }
            case .lockScreen:
                lockDirs.forEach { try? fm.removeItem(at: $0) }
                removeDefaults(keys: ["beans.lyricBackground.image", "beans.lyricBackground.data"])
            case .homeDetail:
                DiscoverCache.shared.clearAll(); DetailSongsCache.shared.clearAll()
                ArtistHomeCache.shared.clearAll(); SyncedPlaylistCache.shared.clearAll()
                removeDefaults(keys: homeKeys, prefixes: ["beans.playlistSquare.cache."])
            case .lyrics:
                removeDefaults(prefixes: ["beans.lyrics.cache.v1."])
            case .network:
                URLCache.shared.removeAllCachedResponses()
            case .videoDanmaku:
                videoURLs.forEach { try? fm.removeItem(at: $0) }
            case .logs:
                BeansLogger.shared.clear()
            }
            DispatchQueue.main.async { completion() }
        }
    }

    static func format(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        let f = ByteCountFormatter()
        f.allowedUnits = [.useKB, .useMB, .useGB]
        f.countStyle = .file
        return f.string(fromByteCount: bytes)
    }
}
