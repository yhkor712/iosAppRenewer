import Foundation

/// 只使用实际安装成功的签名时间。记录按开始时间从新到旧排列。
enum ConnectionPlan: Equatable {
    case needsFirstInstall
    case waitUntil(Date)
    case retryAfter(Date)
    case checkDevice

    init(history: [RunRecord], now: Date = Date()) {
        guard let success = history.first(where: { $0.result == .success }),
              let expiry = success.expiry else {
            self = .needsFirstInstall
            return
        }
        let start = expiry.addingTimeInterval(-48 * 3600)
        if now < start {
            self = .waitUntil(start)
            return
        }
        // 即使拿到的签名仍不足两天，也避免每分钟重复编译安装。
        if let last = history.first {
            let retry = (last.end ?? last.start).addingTimeInterval(Self.retryInterval)
            if now < retry {
                self = .retryAfter(retry)
                return
            }
        }
        self = .checkDevice
    }

    var text: String {
        switch self {
        case .needsFirstInstall: "请先点一次「立即续签」"
        case .waitUntil(let date): timeText(date) + " 起检测"
        case .retryAfter(let date): timeText(date) + " 后重试"
        case .checkDevice: "等待手机连接并解锁"
        }
    }

    // 定时任务可能在补救编译时排队。取得锁后再判断，避免同一轮装两次。
    static func shouldRunWeekly(_ app: AppItem, runs: [RunRecord], now: Date = Date()) -> Bool {
        guard app.weeklyEnabled, !app.weekdays.isEmpty else { return false }
        guard let last = runs.first(where: { $0.appID == app.id }), last.trigger == .connected
        else { return true }
        return !last.isRunning && now.timeIntervalSince(last.end ?? last.start) >= retryInterval
    }

    private static let retryInterval: TimeInterval = 30 * 60

    static func shouldRenew(_ app: AppItem, runs: [RunRecord], now: Date = Date(),
                            deviceReady: (String) -> Bool = XcodeInfo.deviceReady) -> Bool {
        guard app.fallbackEnabled else { return false }
        // 同一分钟优先交给日常定时。错过定时时，下一轮检测仍可补救。
        if app.weeklyEnabled {
            let c = Calendar.current.dateComponents([.weekday, .hour, .minute], from: now)
            if app.weekdays.contains((c.weekday ?? 0) - 1), app.hour == c.hour, app.minute == c.minute {
                return false
            }
        }
        let history = runs.filter { $0.appID == app.id }
        guard !history.contains(where: { $0.isRunning }),
              ConnectionPlan(history: history, now: now) == .checkDevice else { return false }
        return deviceReady(app.deviceID)
    }
}

extension XcodeInfo {
    // 直接向指定 UDID 查询，已配对但离线的设备不会通过。
    static func deviceReady(_ id: String) -> Bool {
        guard !id.isEmpty,
              let response = try? Shell.capture("/usr/bin/xcrun", [
                "devicectl", "device", "info", "lockState", "--device", id,
                "--timeout", "12", "--json-output", "-"
              ]), response.status == 0 else { return false }
        return unlocked(response.out)
    }

    static func unlocked(_ data: Data) -> Bool {
        struct Reply: Decodable {
            struct State: Decodable { let passcodeRequired: Bool; let unlockedSinceBoot: Bool }
            let result: State
        }
        guard let state = try? JSONDecoder().decode(Reply.self, from: data).result else { return false }
        return state.unlockedSinceBoot && !state.passcodeRequired
    }
}
