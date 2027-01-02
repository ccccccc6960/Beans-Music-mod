import ActivityKit
import SwiftUI
import WidgetKit

/// 灵动岛 / 锁屏实时活动歌词扩展。
/// 共享属性定义在主 App 的 Beans/BeansLyricsActivityAttributes.swift，
/// 由 project.yml 同时编入本扩展；不使用 App Group，状态由主 App 本地 update。
@main
struct BeansLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        BeansLyricsLiveActivity()
    }
}

struct BeansLyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BeansLyricsActivityAttributes.self) { context in
            // 锁屏 banner
            HStack(alignment: .top, spacing: 12) {
                coverBadge(state: context.state, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(context.state.title)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        Text(context.state.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    Text(context.state.currentLine)
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(2)
                    if !context.state.nextLine.isEmpty {
                        Text(context.state.nextLine)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    progressView(state: context.state)
                        .padding(.top, 2)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .activityBackgroundTint(backgroundColor(state: context.state))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    coverBadge(state: context.state, size: 40)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.title)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        Text(context.state.artist)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.currentLine)
                            .font(.system(size: 16, weight: .bold))
                            .lineLimit(2)
                        if !context.state.nextLine.isEmpty {
                            Text(context.state.nextLine)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }
                        progressView(state: context.state)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                coverBadge(state: context.state, size: 22)
            } compactTrailing: {
                Text(context.state.currentLine)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 86)
            } minimal: {
                Image(systemName: context.state.isPlaying ? "music.note" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .keylineTint(tintColor(state: context.state))
        }
    }

    /// 无 App Group 时扩展拿不到封面图文件，用封面主色圆徽 + 音符代替封面小图。
    private func coverBadge(
        state: BeansLyricsActivityAttributes.ContentState,
        size: CGFloat
    ) -> some View {
        ZStack {
            Circle()
                .fill(tintColor(state: state))
            Image(systemName: state.isPlaying ? "music.note" : "pause.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func progressView(state: BeansLyricsActivityAttributes.ContentState) -> some View {
        if state.isPlaying,
           let start = state.playbackStartDate,
           let end = state.playbackEndDate,
           end > start {
            ProgressView(timerInterval: start...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.linear)
            .tint(.white.opacity(0.85))
        } else if state.duration > 0 {
            ProgressView(value: min(max(state.progress / state.duration, 0), 1))
                .progressViewStyle(.linear)
                .tint(.white.opacity(0.85))
        }
    }

    private func tintColor(state: BeansLyricsActivityAttributes.ContentState) -> Color {
        Color(red: state.tintRed, green: state.tintGreen, blue: state.tintBlue)
    }

    private func backgroundColor(state: BeansLyricsActivityAttributes.ContentState) -> Color {
        // 封面主色压暗做锁屏背景，保证白字可读。
        Color(
            red: state.tintRed * 0.45,
            green: state.tintGreen * 0.45,
            blue: state.tintBlue * 0.45
        )
    }
}
