import Foundation

// MARK: - 数据

struct AppItem: Codable, Identifiable, Hashable {
    var id = String(UUID().uuidString.prefix(8)).lowercased()
    var name: String
    var projectPath: String          // .xcodeproj 或 .xcworkspace
    var scheme: String
    var configuration = "Debug"
    var deviceID: String
    var deviceName: String
    var scheduleOn = true
    var onConnect: Bool?
    // 旧版两种方式互斥。首次修改之前保留原有选择，包括完全关闭的项目。
    var weeklyOn: Bool? = nil
    var weeklyEnabled: Bool {
        get { scheduleOn && (weeklyOn ?? (onConnect != true)) }
        set { setAutomation(weekly: newValue, fallback: fallbackEnabled) }
    }
    var fallbackEnabled: Bool {
        get { scheduleOn && onConnect == true }
        set { setAutomation(weekly: weeklyEnabled, fallback: newValue) }
    }
    private mutating func setAutomation(weekly: Bool, fallback: Bool) {
        weeklyOn = weekly
        onConnect = fallback
        scheduleOn = weekly || fallback
    }
    var weekdays: [Int] = [0, 3]     // 0=周日 … 6=周六，和 launchd 一致
    var hour = 23
    var minute = 0

    var projectArgs: [String] {
        [projectPath.hasSuffix(".xcworkspace") ? "-workspace" : "-project", projectPath]
    }

    var nextRun: Date? {
        guard weeklyEnabled else { return nil }
        return weekdays.compactMap {
            Calendar.current.nextDate(after: Date(),
                matching: DateComponents(hour: hour, minute: minute, weekday: $0 + 1), matchingPolicy: .nextTime)
        }.min()
    }

    var scheduleText: String {
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let days = [1, 2, 3, 4, 5, 6, 0].filter(weekdays.contains).map { names[$0] }.joined(separator: "、")
        return days + String(format: " %02d:%02d", hour, minute)
    }
}

enum RunResult: String, Codable { case running, success, failed, buildOnly }
enum Trigger: String, Codable { case manual, scheduled, connected, legacy }

struct RunRecord: Codable, Identifiable, Hashable {
    var id: String
    var appID: String
    var trigger: Trigger
    var start: Date
    var end: Date?
    var result: RunResult
    var step: String                 // 进行中的步骤，或结果说明
    var expiry: Date?                // 只有装到手机后才有意义
    var bundleIDs: [String] = []
    var pid: Int32 = 0

    var isRunning: Bool { result == .running && kill(pid, 0) == 0 }
    var isInterrupted: Bool { result == .running && !isRunning }
}

// MARK: - 文件位置

enum Paths {
    static let env = ProcessInfo.processInfo.environment
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let base = env["APPRENEW_HOME"].map { URL(fileURLWithPath: $0) }
        ?? home.appendingPathComponent("Library/Application Support/AppRenew")
    static let apps = base.appendingPathComponent("apps.json")
    static let runs = base.appendingPathComponent("runs")
    static let agents = home.appendingPathComponent("Library/LaunchAgents")
    static let profiles = home.appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles")
    static func run(_ id: String) -> URL { runs.appendingPathComponent(id) }
    static func log(_ id: String) -> URL { run(id).appendingPathComponent("log.txt") }
    static func build(_ appID: String) -> URL {
        home.appendingPathComponent("Library/Caches/AppRenew/\(appID)")
    }
}

enum Storage {
    static func loadApps() throws -> [AppItem] {
        guard FileManager.default.fileExists(atPath: Paths.apps.path) else { return [] }
        return try decoder.decode([AppItem].self, from: Data(contentsOf: Paths.apps))
    }

    static func saveApps(_ apps: [AppItem]) throws {
        try FileManager.default.createDirectory(at: Paths.base, withIntermediateDirectories: true)
        try encoder.encode(apps).write(to: Paths.apps, options: .atomic)
    }

    static func loadRuns() -> [RunRecord] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Paths.runs, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap {
            guard let data = try? Data(contentsOf: $0.appendingPathComponent("record.json")) else { return nil }
            return try? decoder.decode(RunRecord.self, from: data)
        }.sorted { $0.start > $1.start }
    }

    static func save(_ run: RunRecord) throws {
        try FileManager.default.createDirectory(at: Paths.run(run.id), withIntermediateDirectories: true)
        try encoder.encode(run).write(to: Paths.run(run.id).appendingPathComponent("record.json"), options: .atomic)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()
}

func timeText(_ date: Date) -> String {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.string(from: date)
}

struct Failure: Error, LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - 执行外部命令

enum Shell {
    /// 输出直接写进日志；超时会结束进程。
    static func run(_ exe: String, _ args: [String], log: FileHandle, timeout: TimeInterval) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = log
        p.standardError = log
        try p.run()
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        p.waitUntilExit()
        killer.cancel()
        return p.terminationStatus
    }

    static func capture(_ exe: String, _ args: [String]) throws -> (status: Int32, out: Data) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }
}

// MARK: - Xcode 查询

struct Device: Hashable, Identifiable { var id: String; var name: String }

enum XcodeInfo {
    static func schemes(project: String) throws -> [String] {
        let flag = project.hasSuffix(".xcworkspace") ? "-workspace" : "-project"
        let r = try Shell.capture("/usr/bin/xcodebuild", ["-list", "-json", flag, project])
        let json = try? JSONSerialization.jsonObject(with: r.out) as? [String: Any]
        let info = (json?["project"] ?? json?["workspace"]) as? [String: Any]
        guard let list = info?["schemes"] as? [String], !list.isEmpty else {
            throw Failure("读不到这个项目的 Scheme，请先用 Xcode 打开一次确认能编译。")
        }
        return list
    }

    /// 已配对的实体 iPhone / iPad，不含模拟器
    static func devices() throws -> [Device] {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("devices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try Shell.capture("/usr/bin/xcrun", ["devicectl", "list", "devices", "--json-output", file.path])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let list = (json?["result"] as? [String: Any])?["devices"] as? [[String: Any]] ?? []
        return list.compactMap { d in
            let hw = d["hardwareProperties"] as? [String: Any]
            let conn = d["connectionProperties"] as? [String: Any]
            guard let udid = hw?["udid"] as? String,
                  ["iOS", "iPadOS"].contains(hw?["platform"] as? String ?? ""),
                  conn?["transportType"] as? String != "sameMachine",
                  conn?["pairingState"] as? String == "paired" else { return nil }
            let name = (d["deviceProperties"] as? [String: Any])?["name"] as? String ?? udid
            return Device(id: udid, name: name)
        }
    }

    /// app 和扩展（小组件等）的 Bundle ID
    static func bundleIDs(_ app: AppItem) -> [String] {
        let isWorkspace = app.projectPath.hasSuffix(".xcworkspace")
        let args = app.projectArgs + (isWorkspace ? ["-scheme", app.scheme] : ["-alltargets"])
            + ["-configuration", app.configuration, "-showBuildSettings", "-json"]
        guard let r = try? Shell.capture("/usr/bin/xcodebuild", args),
              let list = try? JSONSerialization.jsonObject(with: r.out) as? [[String: Any]] else { return [] }
        return list.compactMap { t in
            guard let s = t["buildSettings"] as? [String: Any], let type = s["PRODUCT_TYPE"] as? String,
                  type.contains("application") || type.contains("extension") else { return nil }
            return s["PRODUCT_BUNDLE_IDENTIFIER"] as? String
        }
    }
}

// MARK: - 描述文件

struct Profile {
    var bundleID: String
    var expiry: Date

    init?(_ url: URL) {
        guard let r = try? Shell.capture("/usr/bin/security", ["cms", "-D", "-i", url.path]),
              let d = try? PropertyListSerialization.propertyList(from: r.out, format: nil) as? [String: Any],
              let expiry = d["ExpirationDate"] as? Date,
              let ent = d["Entitlements"] as? [String: Any],
              let appID = ent["application-identifier"] as? String,
              let dot = appID.firstIndex(of: ".") else { return nil }
        self.expiry = expiry
        bundleID = String(appID[appID.index(after: dot)...])   // 去掉团队 ID
    }
}
