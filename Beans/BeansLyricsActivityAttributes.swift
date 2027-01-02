import ActivityKit
import Foundation

/// 灵动岛 / 锁屏实时活动歌词的共享属性。
/// 本文件同时编入主 App 与 BeansLiveActivity 扩展（见 project.yml），
/// 不要在这里引用主 App 的其他类型。
@available(iOS 16.2, *)
struct BeansLyricsActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        /// 当前歌词行；无歌词时为「歌名 - 歌手」或空串。
        var currentLine: String
        /// 下一行歌词，可为空串。
        var nextLine: String
        var isPlaying: Bool
        /// 已播放秒数（暂停时冻结显示进度用）。
        var progress: Double
        var duration: Double
        /// 播放中进度条自动走字的起止时间；暂停时为 nil。
        var playbackStartDate: Date?
        var playbackEndDate: Date?
        /// 封面主色（0~1），扩展据此给背景着色。
        var tintRed: Double
        var tintGreen: Double
        var tintBlue: Double
    }

    /// 歌曲唯一标识；切歌时结束旧活动、按新歌重新发起。
    let songKey: String
}
