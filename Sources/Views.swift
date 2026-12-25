import SwiftUI
import UniformTypeIdentifiers

// MARK: - 状态显示

struct Health {
    var color: Color, icon: String, text: String

    init(expiry: Date?) {
        guard let expiry else { (color, icon, text) = (.secondary, "questionmark.circle.fill", "还没有成功续签过"); return }
        let left = expiry.timeIntervalSinceNow
        if left <= 0 { (color, icon, text) = (.red, "xmark.octagon.fill", "签名已过期"); return }
        let days = Int(left / 86400), hours = Int(left / 3600) % 24
        text = days > 0 ? "还剩 \(days) 天 \(hours) 小时" : "还剩 \(max(hours, 1)) 小时"
        (color, icon) = left < 2 * 86400 ? (.orange, "exclamationmark.triangle.fill") : (.green, "checkmark.seal.fill")
    }
}

extension RunRecord {
    var statusIcon: (name: String, color: Color, text: String) {
        if isInterrupted { return ("exclamationmark.circle.fill", .orange, "中断") }
        switch result {
        case .running: return ("arrow.triangle.2.circlepath", .blue, "进行中")
        case .success: return ("checkmark.circle.fill", .green, "成功")
        case .failed: return ("xmark.circle.fill", .red, "失败")
        case .buildOnly: return ("hammer.circle.fill", .secondary, "测试")
        }
    }
    var triggerText: String {
        switch trigger { case .manual: "手动"; case .scheduled: "定时"; case .connected: "补救"; case .legacy: "旧脚本" }
    }
}

// MARK: - 主窗口

struct MainView: View {
    @EnvironmentObject var store: Store
    @State private var selection: String?
    @State private var adding = false

    var body: some View {
        NavigationSplitView {
            List(store.apps, selection: $selection) { app in
                let health = Health(expiry: store.lastSuccess(app)?.expiry)
                HStack(spacing: 10) {
                    Image(systemName: health.icon).foregroundStyle(health.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                        Text(store.isBusy(app) ? "续签中…" : health.text).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 3)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .toolbar { Button("添加 app", systemImage: "plus") { adding = true } }
        } detail: {
            if let app = store.apps.first(where: { $0.id == selection }) {
                DetailView(app: app).id(app.id)
            } else {
                ContentUnavailableView {
                    Label(store.apps.isEmpty ? "还没有 app" : "选一个 app", systemImage: "iphone")
                } description: {
                    Text("添加一个 Xcode 项目，就可以手动或定时续签。")
                } actions: {
                    Button("添加 app…") { adding = true }
                }
            }
        }
        .frame(minWidth: 780, minHeight: 560)
        .onAppear { selection = selection ?? store.apps.first?.id }
        .sheet(isPresented: $adding) { AddView { selection = $0 } }
        .alert("出错了", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好") {}
        } message: { Text(store.error ?? "") }
    }
}

// MARK: - 单个 app

struct DetailView: View {
    @EnvironmentObject var store: Store
    let app: AppItem
    @State private var logRun: RunRecord?
    @State private var confirmRemove = false

    var body: some View {
        let runs = store.runs(app)
        let success = store.lastSuccess(app)
        let health = Health(expiry: success?.expiry)
        let busy = store.isBusy(app)

        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: health.icon).font(.system(size: 34)).foregroundStyle(health.color)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(health.text).font(.title2.weight(.semibold))
                        if let expiry = success?.expiry {
                            Text("手机上的签名到 \(timeText(expiry))").foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button { store.renewNow(app) } label: {
                        Text(busy ? "续签中…" : "立即续签").frame(minWidth: 70)
                    }
                    .controlSize(.large).buttonStyle(.borderedProminent).disabled(busy)
                }
                .padding(.vertical, 4)
                if busy {
                    HStack { ProgressView().controlSize(.small); Text(store.current(app)?.step ?? "准备中") }
                }
                LabeledContent("上次成功", value: success.map { timeText($0.end ?? $0.start) } ?? "—")
                if let last = runs.first(where: { !$0.isRunning }), last.result == .failed || last.isInterrupted {
                    Label("最近一次没有成功：\(last.isInterrupted ? "运行被中断" : last.step)", systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red).lineLimit(4).textSelection(.enabled)
                }
            }

            if let old = Scheduler.legacySchedule(for: app) {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("旧脚本的定时还在运行")
                            Text(verbatim: oldText(old)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("由本工具接管") { store.takeOver(app) }.disabled(busy)
                    }
                }
            }

            Section("续签设置") {
                ScheduleEditor(app: Binding(get: { app }, set: { store.save($0) }))
                    .disabled(busy)
                TimelineView(.everyMinute) { context in
                    if let next = app.nextRun {
                        LabeledContent("下次定时续签", value: timeText(next))
                    }
                    if app.fallbackEnabled {
                        LabeledContent("补救状态", value: busy ? "续签中…" : ConnectionPlan(history: runs, now: context.date).text)
                    }
                }
            }

            Section("续签记录") {
                if runs.isEmpty { Text("还没有记录").foregroundStyle(.secondary) }
                ForEach(runs) { run in
                    Button { logRun = run } label: { RunRow(run: run) }.buttonStyle(.plain)
                }
            }

            Section("app 信息") {
                LabeledContent("项目") { Text(app.projectPath).textSelection(.enabled) }
                LabeledContent("Scheme", value: "\(app.scheme)（\(app.configuration)）")
                LabeledContent("安装到", value: app.deviceName)
                Button("从工具移除…", role: .destructive) { confirmRemove = true }.disabled(busy)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(app.name)
        .sheet(item: $logRun) { LogView(run: $0) }
        .confirmationDialog("移除 \(app.name)？", isPresented: $confirmRemove) {
            Button("移除", role: .destructive) { store.remove(app) }
        } message: { Text("会取消它的定时。项目文件和手机上的 app 都不受影响。") }
    }

    private func oldText(_ old: (days: [Int], hour: Int, minute: Int)) -> String {
        var copy = app
        (copy.weekdays, copy.hour, copy.minute) = (old.days, old.hour, old.minute)
        return "\(copy.scheduleText)。接管后沿用同样的时间，旧定时会停掉。"
    }
}

struct RunRow: View {
    let run: RunRecord
    var body: some View {
        let s = run.statusIcon
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: s.name).foregroundStyle(s.color)
            Text(s.text).frame(width: 44, alignment: .leading)
            Text(timeText(run.start)).monospacedDigit()
            Text(run.triggerText).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            Text(run.step).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}

struct LogView: View {
    @Environment(\.dismiss) private var dismiss
    let run: RunRecord
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(run.statusIcon.text) · \(timeText(run.start)) · \(run.triggerText)").font(.headline)
            Text(run.step).textSelection(.enabled)
            ScrollView {
                Text(text.isEmpty ? "没有日志" : text).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([Paths.log(run.id)]) }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 640, height: 460)
        .onAppear { text = (try? String(contentsOf: Paths.log(run.id), encoding: .utf8)) ?? "" }
    }
}

// MARK: - 定时

struct ScheduleEditor: View {
    @Binding var app: AppItem

    private var time: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: app.hour, minute: app.minute, second: 0, of: Date()) ?? Date() },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                var new = app
                (new.hour, new.minute) = (c.hour ?? 23, c.minute ?? 0)
                app = new
            })
    }

    var body: some View {
        Toggle("每周定时续签", isOn: $app.weeklyEnabled)
        if app.weeklyEnabled { weeklyControls }
        Toggle("到期前 48 小时自动补救", isOn: $app.fallbackEnabled)
        if app.fallbackEnabled {
            Text("签名剩余不超过 48 小时或已过期时，每分钟检测一次。手机连接并解锁后自动续签。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var weeklyControls: some View {
        LabeledContent("星期") {
            HStack(spacing: 4) {
                ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { day in
                    Toggle(["日", "一", "二", "三", "四", "五", "六"][day], isOn: Binding(
                        get: { app.weekdays.contains(day) },
                        set: { on in
                            let days = on ? app.weekdays + [day] : app.weekdays.filter { $0 != day }
                            if !days.isEmpty { app.weekdays = days.sorted() }   // 至少留一天
                        }))
                    .toggleStyle(.button)
                }
            }
        }
        DatePicker("时间", selection: time, displayedComponents: .hourAndMinute)
        if app.weekdays.count == 1 {
            Label("免费 Apple ID 的签名只有 7 天，建议至少选两天，失败了还有一次机会。", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

// MARK: - 添加

struct AddView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    var onAdd: (String) -> Void
    @State private var app = AppItem(name: "", projectPath: "", scheme: "", deviceID: "", deviceName: "")
    @State private var schemes: [String] = []
    @State private var devices: [Device] = []
    @State private var loading = false
    @State private var loadingDevices = true
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("app") {
                    LabeledContent("Xcode 项目") {
                        HStack {
                            if !app.projectPath.isEmpty { Text((app.projectPath as NSString).lastPathComponent) }
                            if loading { ProgressView().controlSize(.small) }
                            Button("选择…", action: choose).disabled(loading)
                        }
                    }
                    if !schemes.isEmpty {
                        TextField("名称", text: $app.name)
                        Picker("Scheme", selection: $app.scheme) { ForEach(schemes, id: \.self, content: Text.init) }
                        Picker("版本", selection: $app.configuration) { Text("Debug").tag("Debug"); Text("Release").tag("Release") }
                    }
                    if loadingDevices {
                        LabeledContent("安装到") { ProgressView().controlSize(.small) }
                    } else if devices.isEmpty {
                        LabeledContent("安装到", value: "没有找到已配对的 iPhone，请先用 Xcode 连接一次")
                    } else {
                        Picker("安装到", selection: $app.deviceID) { ForEach(devices) { Text($0.name).tag($0.id) } }
                    }
                    if let problem { Text(problem).foregroundStyle(.red) }
                }
                Section("续签设置") { ScheduleEditor(app: $app) }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加") {
                    app.deviceName = devices.first { $0.id == app.deviceID }?.name ?? ""
                    if store.save(app) { onAdd(app.id); dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(app.name.isEmpty || app.scheme.isEmpty || app.deviceID.isEmpty || loading)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 520, height: 470)
        .task {
            devices = await Task.detached { (try? XcodeInfo.devices()) ?? [] }.value
            app.deviceID = devices.first?.id ?? ""
            loadingDevices = false
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.message = "选择 .xcodeproj 或 .xcworkspace"
        panel.allowedContentTypes = ["xcodeproj", "xcworkspace"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if store.apps.contains(where: { $0.projectPath == url.path }) { problem = "这个项目已经添加过了。"; return }
        loading = true; problem = nil; schemes = []
        app.projectPath = url.path; app.scheme = ""
        app.name = url.deletingPathExtension().lastPathComponent
        Task {
            do {
                let list = try await Task.detached { try XcodeInfo.schemes(project: url.path) }.value
                schemes = list
                app.scheme = list.first { $0 == app.name } ?? list[0]
            } catch { problem = error.localizedDescription }
            loading = false
        }
    }
}

// MARK: - 入口

struct AppRenewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()
    var body: some Scene {
        Window("续签助手", id: "main") {
            MainView().environmentObject(store)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    store.mainVisible = true
                }
                .onDisappear {
                    store.mainVisible = false
                    NSApp.setActivationPolicy(.accessory)
                }
        }
        .defaultSize(width: 860, height: 680)

        MenuBarExtra("续签助手", systemImage: "arrow.triangle.2.circlepath") {
            RenewalPanel().environmentObject(store)
        }
        .menuBarExtraStyle(.window)
    }
}
