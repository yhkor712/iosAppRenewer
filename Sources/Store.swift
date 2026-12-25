import SwiftUI

@MainActor
final class Store: ObservableObject {
    @Published var apps: [AppItem] = []
    @Published var runs: [RunRecord] = []
    @Published var error: String?
    @Published private var starting: Set<String> = []
    private var timer: Timer?
    var mainVisible = false { didSet { updateMonitoring() } }
    var panelVisible = false { didSet { updateMonitoring() } }

    init() {
        do { apps = try Storage.loadApps() } catch { self.error = "读不到设置：\(error.localizedDescription)" }
        // 本工具被移动过的话，定时里的路径要跟着更新
        for app in apps { attempt { try Scheduler.sync(app) } }
    }

    // 后台由 launchd 独立续签，只有显示窗口或面板时才需要读取记录。
    private func updateMonitoring() {
        timer?.invalidate()
        timer = nil
        guard mainVisible || panelVisible else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        let new = Storage.loadRuns()
        if new != runs { runs = new }
    }

    func runs(_ app: AppItem) -> [RunRecord] { runs.filter { $0.appID == app.id } }
    func lastSuccess(_ app: AppItem) -> RunRecord? { runs(app).first { $0.result == .success } }
    func current(_ app: AppItem) -> RunRecord? { runs(app).first { $0.isRunning } }
    func isBusy(_ app: AppItem) -> Bool { starting.contains(app.id) || current(app) != nil }

    /// 返回是否保存成功；失败时界面和磁盘都维持原样
    @discardableResult
    func save(_ app: AppItem) -> Bool {
        var list = apps
        if let i = list.firstIndex(where: { $0.id == app.id }) { list[i] = app } else { list.append(app) }
        return attempt {
            try Storage.saveApps(list)
            apps = list
            try Scheduler.sync(app)
        }
    }

    func remove(_ app: AppItem) {
        attempt {
            try Scheduler.remove(app.id)
            let list = apps.filter { $0.id != app.id }
            try Storage.saveApps(list)
            apps = list
        }
    }

    func renewNow(_ app: AppItem) {
        guard !isBusy(app) else { return }
        attempt {
            let p = Process()
            p.executableURL = Bundle.main.executableURL
            p.arguments = ["--renew", app.id]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { _ in
                Task { @MainActor in self.starting.remove(app.id); self.refresh() }
            }
            try p.run()
            starting.insert(app.id)
        }
    }

    func takeOver(_ app: AppItem) {
        guard let old = Scheduler.legacySchedule(for: app) else { return }
        var new = app
        new.weeklyEnabled = true
        (new.weekdays, new.hour, new.minute) = (old.days, old.hour, old.minute)
        // 新定时先生效，再停旧的，中间不会断档
        if save(new) { attempt { try Scheduler.retireLegacy() } }
        objectWillChange.send()
    }

    @discardableResult
    private func attempt(_ work: () throws -> Void) -> Bool {
        do { try work(); return true } catch { self.error = error.localizedDescription; return false }
    }
}
