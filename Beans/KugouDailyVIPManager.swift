import Foundation
import UIKit

/// 酷狗概念版每日 VIP 自动领取。
///
/// 接口与参数参考 KuGouMusicApi 的 youth_day_vip、youth_day_vip_upgrade、
/// youth_vip 模块；Beans 的酷狗登录本身使用概念版 appid=3116，因此直接复用
/// 已保存的 userid/token/mid/dfid，不再要求用户二次登录。
@MainActor
final class KugouDailyVIPManager: ObservableObject {
    static let shared = KugouDailyVIPManager()

    static let enabledKey = "beans.kugou.dailyVIP.enabled"
    private static let stateKey = "beans.kugou.dailyVIP.state.v1"
    private static let adInterval: TimeInterval = 5 * 60
    private static let maxAdClaims = 8

    @Published private(set) var isRunning = false
    @Published private(set) var statusText = "尚未签到"
    @Published private(set) var adClaimCount = 0
    @Published private(set) var vipEndTime = ""

    private struct State: Codable {
        var userId: String
        var day: String
        var listenDone = false
        var upgradeDone = false
        var adClaimCount = 0
        var lastAdAttemptAt: TimeInterval = 0
        var lastAttemptAt: TimeInterval = 0
        var statusText = "尚未签到"
        var vipEndTime = ""

        var isComplete: Bool {
            listenDone && upgradeDone && adClaimCount >= KugouDailyVIPManager.maxAdClaims
        }
    }

    private var state: State?
    private var runTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private init() {
        UserDefaults.standard.register(defaults: [Self.enabledKey: true])
        loadState()
        NotificationCenter.default.addObserver(
            forName: .beansKugouLoginDidUpdate,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.loadState()
                self?.runIfNeeded()
            }
        }
    }

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled {
            runIfNeeded(force: true)
        } else {
            runTask?.cancel()
            runTask = nil
            isRunning = false
            endBackgroundTask()
            updateStatus("自动签到已关闭")
        }
    }

    /// App 打开或回到前台时调用。当天已完成、未登录或开关关闭时直接返回；
    /// 广告奖励未满时会在 App 保持运行期间按 5 分钟间隔继续领取。
    func runIfNeeded(force: Bool = false) {
        guard isEnabled else {
            updateStatus("自动签到已关闭")
            return
        }
        let auth = KugouMusicAuth.shared
        guard auth.isLoggedIn else {
            updateStatus("登录酷狗后自动签到")
            return
        }
        prepareState(userId: auth.userId)
        guard let state, !state.isComplete else {
            if state?.isComplete == true { updateStatus(completedStatusText()) }
            return
        }
        guard runTask == nil else { return }
        if !force,
           state.lastAttemptAt > 0,
           Date().timeIntervalSince1970 - state.lastAttemptAt < 60 {
            return
        }

        isRunning = true
        beginBackgroundTask()
        runTask = Task { [weak self] in
            await self?.performDailyClaims()
            guard let self else { return }
            self.runTask = nil
            self.isRunning = false
            self.endBackgroundTask()
        }
    }

    func runNow() {
        runIfNeeded(force: true)
    }

    private func performDailyClaims() async {
        let auth = KugouMusicAuth.shared
        guard auth.isLoggedIn else {
            updateStatus("登录酷狗后自动签到")
            return
        }
        prepareState(userId: auth.userId)
        guard var current = state else { return }
        current.lastAttemptAt = Date().timeIntervalSince1970
        save(current)

        var messages: [String] = []

        if !current.listenDone {
            updateStatus("正在领取今日畅听 VIP…")
            do {
                let result = try await KugouMusicAPI.shared.claimKugouDailyVIP(day: current.day)
                if result.isSuccess || result.isAlreadyClaimed {
                    current.listenDone = true
                    messages.append(result.isAlreadyClaimed ? "今日畅听 VIP 已领取" : "畅听 VIP 领取成功")
                } else {
                    messages.append(result.displayMessage(fallback: "畅听 VIP 领取失败"))
                }
            } catch {
                messages.append("畅听 VIP 领取失败：\(error.localizedDescription)")
            }
            save(current)
        }

        if !current.upgradeDone {
            updateStatus("正在升级概念会员…")
            do {
                let result = try await KugouMusicAPI.shared.upgradeKugouDailyVIP()
                if result.isSuccess || result.isAlreadyClaimed {
                    current.upgradeDone = true
                    messages.append(result.isAlreadyClaimed ? "概念会员今日已升级" : "概念会员升级成功")
                } else {
                    messages.append(result.displayMessage(fallback: "概念会员升级失败"))
                }
            } catch {
                messages.append("概念会员升级失败：\(error.localizedDescription)")
            }
            save(current)
        }

        while current.adClaimCount < Self.maxAdClaims, !Task.isCancelled {
            let now = Date().timeIntervalSince1970
            let nextAllowed = current.lastAdAttemptAt + Self.adInterval
            if current.lastAdAttemptAt > 0, now < nextAllowed {
                let wait = nextAllowed - now
                updateStatus("广告奖励已领 \(current.adClaimCount)/\(Self.maxAdClaims)，等待继续领取")
                do {
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }
                // 睡眠期间可能跨天或切换账号，重新准备状态。
                let latestAuth = KugouMusicAuth.shared
                guard latestAuth.isLoggedIn else { break }
                prepareState(userId: latestAuth.userId)
                guard let refreshed = state else { break }
                current = refreshed
                if current.isComplete { break }
                continue
            }

            updateStatus("正在领取广告 VIP 时长 \(current.adClaimCount + 1)/\(Self.maxAdClaims)…")
            current.lastAdAttemptAt = Date().timeIntervalSince1970
            save(current)
            do {
                let result = try await KugouMusicAPI.shared.claimKugouAdVIP()
                if result.isSuccess {
                    current.adClaimCount = min(Self.maxAdClaims, current.adClaimCount + 1)
                    let award = result.awardHours > 0 ? "（+\(result.awardHours) 小时）" : ""
                    messages.append("广告奖励 \(current.adClaimCount)/\(Self.maxAdClaims)\(award)")
                } else if result.isExhausted {
                    current.adClaimCount = Self.maxAdClaims
                    messages.append("今日广告奖励已领满")
                } else {
                    messages.append(result.displayMessage(fallback: "广告奖励领取失败"))
                    save(current)
                    break
                }
            } catch {
                messages.append("广告奖励领取失败：\(error.localizedDescription)")
                save(current)
                break
            }
            save(current)
        }

        if let detail = try? await KugouMusicAPI.shared.kugouVIPDetail(),
           !detail.endTime.isEmpty {
            current.vipEndTime = detail.endTime
            if detail.isVIP {
                KugouMusicAuth.shared.updateVIPType(max(1, KugouMusicAuth.shared.vipType))
            }
        }
        save(current)

        if current.isComplete {
            updateStatus(completedStatusText())
        } else if !messages.isEmpty {
            updateStatus(messages.joined(separator: "；"))
        }
        BeansLogger.shared.log("酷狗每日 VIP：\(statusText)", level: .info)
    }

    private func completedStatusText() -> String {
        if let state, !state.vipEndTime.isEmpty {
            return "今日已领满 · VIP 至 \(state.vipEndTime)"
        }
        return "今日已领满"
    }

    private func prepareState(userId: String) {
        let day = Self.beijingDay()
        if let state, state.userId == userId, state.day == day {
            publish(state)
            return
        }
        let next = State(userId: userId, day: day)
        save(next)
    }

    private func loadState() {
        if let data = UserDefaults.standard.data(forKey: Self.stateKey),
           let decoded = try? JSONDecoder().decode(State.self, from: data) {
            state = decoded
            let auth = KugouMusicAuth.shared
            if auth.isLoggedIn, decoded.userId == auth.userId, decoded.day == Self.beijingDay() {
                publish(decoded)
                return
            }
        }
        if !isEnabled {
            statusText = "自动签到已关闭"
        } else if !KugouMusicAuth.shared.isLoggedIn {
            statusText = "登录酷狗后自动签到"
        } else {
            statusText = "尚未签到"
        }
    }

    private func save(_ next: State) {
        state = next
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: Self.stateKey)
        }
        publish(next)
    }

    private func publish(_ state: State) {
        adClaimCount = state.adClaimCount
        vipEndTime = state.vipEndTime
        statusText = state.isComplete ? completedStatusText() : state.statusText
    }

    private func updateStatus(_ text: String) {
        statusText = text
        guard var current = state else { return }
        current.statusText = text
        state = current
        if let data = try? JSONEncoder().encode(current) {
            UserDefaults.standard.set(data, forKey: Self.stateKey)
        }
        adClaimCount = current.adClaimCount
        vipEndTime = current.vipEndTime
    }

    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "BeansKugouDailyVIP") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    private static func beijingDay(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
