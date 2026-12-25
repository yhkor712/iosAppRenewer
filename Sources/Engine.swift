import Foundation

/// 续签一次：换新描述文件 → 编译签名 → 安装到手机 → 写记录。
/// 手动和定时都以独立进程运行（AppRenew --renew <id>），窗口关掉也不会中断。
enum Engine {
    static func renew(appID: String, trigger: Trigger) -> Int32 {
        // 等待其他任务结束后重读设置和签名，检查与写入结果在同一把锁内完成。
        let lock = open(Paths.base.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard lock >= 0 else { return 1 }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { return 1 }
        guard let app = try? Storage.loadApps().first(where: { $0.id == appID }) else { return 1 }
        if trigger == .connected {
            guard ConnectionPlan.shouldRenew(app, runs: Storage.loadRuns()) else { return 0 }
        } else if trigger == .scheduled {
            guard ConnectionPlan.shouldRunWeekly(app, runs: Storage.loadRuns()) else { return 0 }
        }

        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        var run = RunRecord(id: "\(f.string(from: Date()))-\(appID)-\(getpid())", appID: appID, trigger: trigger,
                            start: Date(), result: .running, step: "准备中", pid: getpid())
        let name = app.name
        do {
            try Storage.save(run)
            FileManager.default.createFile(atPath: Paths.log(run.id).path, contents: nil)
            let log = try FileHandle(forWritingTo: Paths.log(run.id))
            // 子进程共用同一个文件，用追加模式避免互相覆盖
            _ = fcntl(log.fileDescriptor, F_SETFL, O_APPEND)
            try perform(app, &run, log)
        } catch {
            run.result = .failed
            run.step = error.localizedDescription
        }
        run.end = Date()
        try? Storage.save(run)
        prune(appID)
        notify("\(name) \(run.result == .failed ? "续签失败" : "续签完成")", run.step)
        return run.result == .failed ? 1 : 0
    }

    private static func perform(_ app: AppItem, _ run: inout RunRecord, _ log: FileHandle) throws {
        let fm = FileManager.default
        func step(_ text: String) {
            run.step = text
            try? Storage.save(run)
            log.write(Data("\n[\(timeText(Date()))] \(text)\n".utf8))
        }

        step("读取项目")
        guard fm.isReadableFile(atPath: app.projectPath),
              (try? fm.contentsOfDirectory(atPath: app.projectPath)) != nil else {
            throw Failure("打不开项目：\(app.projectPath)。可能被移动了，或者没有允许本工具访问那个文件夹。")
        }
        let previous = Storage.loadRuns().first { $0.appID == app.id && !$0.bundleIDs.isEmpty }?.bundleIDs ?? []
        let ids = Set(XcodeInfo.bundleIDs(app) + previous)

        // 旧描述文件没过期时 Xcode 会继续用它，有效期不会变长，所以先移开；编译失败会搬回来
        let backup = Paths.run(run.id).appendingPathComponent("old-profiles")
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        for url in (try? fm.contentsOfDirectory(at: Paths.profiles, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "mobileprovision" {
            if let p = Profile(url), ids.contains(p.bundleID) {
                try fm.moveItem(at: url, to: backup.appendingPathComponent(url.lastPathComponent))
            }
        }

        let products = Paths.build(app.id).appendingPathComponent("Build/Products/\(app.configuration)-iphoneos")
        let built: URL
        let embedded: [Profile]
        do {
            step("编译并重新签名")
            try? fm.removeItem(at: products)
            let status = try Shell.run("/usr/bin/caffeinate", ["-i", "/usr/bin/xcodebuild"] + app.projectArgs + [
                "-scheme", app.scheme, "-configuration", app.configuration,
                "-destination", "generic/platform=iOS", "-derivedDataPath", Paths.build(app.id).path,
                "-allowProvisioningUpdates", "-quiet", "build"], log: log, timeout: 1800)
            guard status == 0 else { throw Failure(explain(Paths.log(run.id), fallback: "编译或签名失败")) }
            let found = try fm.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "app" }
            guard let pick = found.first(where: { $0.deletingPathExtension().lastPathComponent == app.scheme }) ?? found.first else {
                throw Failure("编译完成，但没有产生 iOS app。请检查选的 Scheme。")
            }
            built = pick
            embedded = embeddedProfiles(pick)
            guard !embedded.isEmpty else { throw Failure("编译出来的 app 里没有描述文件，无法安装。") }
        } catch {
            for url in (try? fm.contentsOfDirectory(at: backup, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.moveItem(at: url, to: Paths.profiles.appendingPathComponent(url.lastPathComponent))
            }
            throw error
        }
        run.bundleIDs = embedded.map(\.bundleID)
        // app 和小组件各有一份，以最早到期的为准
        let expiry = embedded.map(\.expiry).min()!

        if Paths.env["APPRENEW_NO_INSTALL"] != nil {
            run.result = .buildOnly
            step("只测试了编译和签名，没有安装；新签名到 \(timeText(expiry))")
            return
        }

        // 手机可能刚好没连上，最多试 5 次，每次隔 1 分钟
        for attempt in 1...5 {
            step("安装到 \(app.deviceName)（第 \(attempt) 次）")
            let status = try Shell.run("/usr/bin/xcrun", ["devicectl", "device", "install", "app", "--device", app.deviceID,
                                                          "--timeout", "120", built.path], log: log, timeout: 300)
            if status == 0 {
                run.result = .success
                run.expiry = expiry
                step("安装成功，可以用到 \(timeText(expiry))")
                return
            }
            if attempt < 5 { sleep(60) }
        }
        throw Failure(explain(Paths.log(run.id),
            fallback: "没有装到手机上。请确认 \(app.deviceName) 已解锁，并和 Mac 在同一个 Wi-Fi"))
    }

    private static func embeddedProfiles(_ app: URL) -> [Profile] {
        let e = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)
        return (e?.compactMap { $0 as? URL } ?? [])
            .filter { $0.lastPathComponent == "embedded.mobileprovision" }.compactMap { Profile($0) }
    }

    /// 从日志里找出能看懂的失败原因
    private static func explain(_ log: URL, fallback: String) -> String {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        if text.contains("No Accounts") || text.contains("No Account for Team") || text.contains("session has expired") {
            return "Xcode 里的 Apple ID 登录失效了。请到 Xcode 的账号设置重新登录。"
        }
        if text.contains("maximum number of installed apps") {
            return "这台手机上免费签名的 app 数量已到上限，请先删掉一个。"
        }
        let line = text.split(separator: "\n").last { $0.lowercased().contains("error:") }
        return line.map { "\(fallback)：\($0.trimmingCharacters(in: .whitespaces).prefix(300))" } ?? "\(fallback)。"
    }

    /// 每个 app 保留最近 100 次记录
    private static func prune(_ appID: String) {
        let history = Storage.loadRuns().filter { $0.appID == appID }
        let lastInstall = history.first { $0.result == .success }?.id
        for old in history.dropFirst(100) where old.id != lastInstall {
            try? FileManager.default.removeItem(at: Paths.run(old.id))
        }
    }

    private static func notify(_ title: String, _ body: String) {
        _ = try? Shell.capture("/usr/bin/osascript", ["-e", "on run argv", "-e",
            "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run", title, body])
    }
}
