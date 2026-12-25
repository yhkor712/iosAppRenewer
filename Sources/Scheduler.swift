import Foundation

/// 每周定时和临期补救分别注册，互不覆盖。
enum Scheduler {
    static let prefix = "yhkor.apprenew."
    static func plistURL(_ appID: String) -> URL { Paths.agents.appendingPathComponent(prefix + appID + ".plist") }

    static func sync(_ app: AppItem) throws {
        try syncJob(app, fallback: false)
        try syncJob(app, fallback: true)
    }

    private static func syncJob(_ app: AppItem, fallback: Bool) throws {
        let id = fallback ? app.id + ".fallback" : app.id
        let enabled = fallback ? app.fallbackEnabled : (app.weeklyEnabled && !app.weekdays.isEmpty)
        guard enabled else { return try removeJob(id) }
        let label = prefix + id
        var plist: [String: Any] = [
            "Label": label,
            "AssociatedBundleIdentifiers": ["yhkor.apprenew"],
        ]
        let executable = Bundle.main.executablePath!
        if fallback {
            plist["ProgramArguments"] = [executable, "--check", app.id]
            plist["RunAtLoad"] = true
            plist["StartInterval"] = 60
        } else {
            plist["ProgramArguments"] = [executable, "--renew", app.id, "--scheduled"]
            plist["StartCalendarInterval"] = app.weekdays.sorted().map {
                ["Weekday": $0, "Hour": app.hour, "Minute": app.minute]
            }
        }
        let env = Paths.env.filter { $0.key.hasPrefix("APPRENEW_") }
        if !env.isEmpty { plist["EnvironmentVariables"] = env }

        let url = plistURL(id)
        if let old = NSDictionary(contentsOf: url), old.isEqual(to: plist), isLoaded(label) { return }
        try FileManager.default.createDirectory(at: Paths.agents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url, options: .atomic)
        bootout(label)
        // bootout 是异步的，马上重新加载可能会失败，稍等再试
        for _ in 0..<10 {
            if try launchctl(["bootstrap", "gui/\(getuid())", url.path]) == 0 { return }
            usleep(300_000)
        }
        throw Failure("定时没有设定成功（launchd 拒绝加载）。")
    }

    static func remove(_ appID: String) throws {
        try removeJob(appID)
        try removeJob(appID + ".fallback")
    }

    private static func removeJob(_ appID: String) throws {
        let url = plistURL(appID)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        bootout(prefix + appID)
        try FileManager.default.removeItem(at: url)
    }

    static func isLoaded(_ label: String) -> Bool {
        (try? launchctl(["print", "gui/\(getuid())/\(label)"])) == 0
    }

    private static func bootout(_ label: String) { _ = try? launchctl(["bootout", "gui/\(getuid())/\(label)"]) }

    private static func launchctl(_ args: [String]) throws -> Int32 {
        try Shell.capture("/bin/launchctl", args).status
    }

    // MARK: 旧的 renew.sh 定时

    static let legacyLabel = Paths.env["APPRENEW_LEGACY"] ?? "yhkor.laundry.renew"   // 环境变量只供测试
    static let legacyURL = Paths.agents.appendingPathComponent(legacyLabel + ".plist")

    /// 旧脚本是否还在负责这个 app；是的话返回它的星期和时间
    static func legacySchedule(for app: AppItem) -> (days: [Int], hour: Int, minute: Int)? {
        guard let d = NSDictionary(contentsOf: legacyURL) as? [String: Any],
              let dir = (d["EnvironmentVariables"] as? [String: String])?["LAUNDRY_PROJECT_DIR"],
              URL(fileURLWithPath: app.projectPath).deletingLastPathComponent().path == dir,
              let slots = d["StartCalendarInterval"] as? [[String: Int]], let first = slots.first else { return nil }
        return (slots.compactMap { $0["Weekday"] }, first["Hour"] ?? 23, first["Minute"] ?? 0)
    }

    /// 停掉旧定时，设定文件移到本工具的文件夹保存（不删除）
    static func retireLegacy() throws {
        try FileManager.default.createDirectory(at: Paths.base, withIntermediateDirectories: true)
        let keep = Paths.base.appendingPathComponent("old-\(Int(Date().timeIntervalSince1970))-\(legacyLabel).plist")
        try FileManager.default.moveItem(at: legacyURL, to: keep)
        bootout(legacyLabel)
    }
}
