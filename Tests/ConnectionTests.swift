import Foundation

@main
enum ConnectionTests {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        var item = AppItem(name: "测试", projectPath: "/tmp/Test.xcodeproj", scheme: "Test",
                           deviceID: "target", deviceName: "iPhone")
        let old = try Storage.decoder.decode(AppItem.self, from: Storage.encoder.encode(item))
        precondition(old.onConnect == nil && old.nextRun != nil)
        item.onConnect = true
        precondition(item.nextRun == nil)
        let success = RunRecord(id: "a", appID: item.id, trigger: .manual,
                                start: now.addingTimeInterval(-5 * 86400), result: .success, step: "完成",
                                expiry: now.addingTimeInterval(48 * 3600))
        var devices = [String]()
        func check(_ runs: [RunRecord], offset: Double = 0, ready: Bool = true) -> Bool {
            ConnectionPlan.shouldRenew(item, runs: runs, now: now.addingTimeInterval(offset)) { id in
                devices.append(id)
                return ready
            }
        }
        precondition(!check([]))
        precondition(!check([success], offset: -1))
        item.scheduleOn = false
        precondition(!check([success]))
        item.scheduleOn = true
        item.onConnect = false
        precondition(!check([success]))
        item.onConnect = true
        var other = success
        other.appID = "other"
        precondition(!check([other]))
        precondition(devices.isEmpty)
        precondition(!check([success], ready: false))
        precondition(check([success]))
        precondition(check([success], offset: 48 * 3600 + 1))
        precondition(devices == ["target", "target", "target"])
        var recent = RunRecord(id: "b", appID: item.id, trigger: .connected, start: now,
                               result: .running, step: "", pid: getpid())
        precondition(!check([recent, success], offset: 3601))
        recent.result = .failed
        recent.end = now
        precondition(!check([recent, success], offset: 1799))
        precondition(check([recent, success], offset: 1800))
        recent.result = .success
        recent.expiry = now.addingTimeInterval(7 * 86400)
        precondition(!check([recent, success], offset: 3601))
        precondition(!XcodeInfo.unlocked(Data("{}".utf8)))
        for locked in [false, true] {
            for booted in [false, true] {
                let json = try JSONSerialization.data(withJSONObject: [
                    "result": ["passcodeRequired": locked, "unlockedSinceBoot": booted]
                ])
                precondition(XcodeInfo.unlocked(json) == (!locked && booted))
            }
        }
        // 旧版仅连接检测 → 两者同时开启，保存后仍保留星期和时间。
        precondition(!item.weeklyEnabled && item.fallbackEnabled)
        item.weeklyEnabled = true
        let saved = try Storage.decoder.decode(AppItem.self, from: Storage.encoder.encode(item))
        precondition(saved.weeklyEnabled && saved.fallbackEnabled && saved.nextRun != nil)
        precondition(saved.weekdays == [0, 3] && saved.hour == 23 && saved.minute == 0)
        item.fallbackEnabled = false
        precondition(item.weeklyEnabled && !item.fallbackEnabled && !check([success]))
        item.weeklyEnabled = false
        precondition(!item.scheduleOn && item.nextRun == nil)
        item.fallbackEnabled = true
        precondition(!item.weeklyEnabled && item.fallbackEnabled)
        precondition(!ConnectionPlan.shouldRunWeekly(item, runs: [], now: now))
        item.weeklyEnabled = true
        let slot = Calendar.current.dateComponents([.weekday, .hour, .minute], from: now)
        item.weekdays = [slot.weekday! - 1]
        item.hour = slot.hour!
        item.minute = slot.minute!
        // 同一分钟只执行日常定时；错过定时后下一轮可以补救。
        precondition(ConnectionPlan.shouldRunWeekly(item, runs: [success], now: now))
        precondition(!check([success]))
        precondition(check([success], offset: 60))
        // 排队的定时任务不会重复执行刚结束的补救。正常的下一次定时照常执行。
        precondition(!ConnectionPlan.shouldRunWeekly(item, runs: [recent, success], now: now))
        precondition(ConnectionPlan.shouldRunWeekly(item, runs: [recent, success], now: now.addingTimeInterval(86400)))
        recent.trigger = .scheduled
        precondition(!check([recent, success], offset: 3600))
        recent.result = .failed
        precondition(!check([recent, success], offset: 60))
        precondition(check([recent, success], offset: 1801))
        item.weeklyEnabled = false
        item.fallbackEnabled = false
        precondition(!item.scheduleOn && !check([success]))
        print("连接检测、定时续签和并行补救测试通过")
    }
}
