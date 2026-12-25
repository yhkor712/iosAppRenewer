import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct RenewalPanel: View {
    @EnvironmentObject private var store: Store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                Text("续签助手").font(.headline)
                Spacer()
                Button("打开主窗口") {
                    NSApp.setActivationPolicy(.regular)
                    openWindow(id: "main")
                    NSApp.activate()
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()

            if let error = store.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).padding(12)
            }
            if store.apps.isEmpty {
                Text("打开主窗口添加要续签的 app").foregroundStyle(.secondary).padding(20)
            } else {
                ViewThatFits(in: .vertical) {
                    rows
                    ScrollView { rows }
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                Text("退出后自动续签仍会运行").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("退出助手") { NSApp.terminate(nil) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .frame(width: 338)
        .onAppear { store.panelVisible = true }
        .onDisappear { store.panelVisible = false }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(store.apps) { app in
                if app.id != store.apps.first?.id { Divider().padding(.leading, 46) }
                RenewalRow(app: app)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RenewalRow: View {
    @EnvironmentObject private var store: Store
    let app: AppItem

    var body: some View {
        let busy = store.isBusy(app)
        let health = Health(expiry: store.lastSuccess(app)?.expiry)
        let latest = store.runs(app).first
        let failed = latest?.result == .failed || latest?.isInterrupted == true
        HStack(spacing: 12) {
            if busy {
                ProgressView().controlSize(.small).frame(width: 18)
            } else {
                Image(systemName: failed ? "exclamationmark.circle.fill" : health.icon)
                    .foregroundStyle(failed ? .red : health.color).font(.title3).frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.headline).lineLimit(1)
                if busy {
                    Text(store.current(app)?.step ?? "准备中…").lineLimit(1)
                } else if failed {
                    Text("上次续签未成功").foregroundStyle(.red)
                } else {
                    Text(health.text)
                }
                if !busy {
                    TimelineView(.everyMinute) { context in
                        VStack(alignment: .leading, spacing: 3) {
                            if let next = app.nextRun {
                                Text("定时 " + timeText(next))
                            }
                            if app.fallbackEnabled {
                                Text("补救 " + ConnectionPlan(history: store.runs(app), now: context.date).text)
                            }
                            if !app.scheduleOn { Text("已关闭自动续签") }
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(busy ? "续签中…" : "立即续签") { store.renewNow(app) }
                .disabled(busy).accessibilityLabel("立即续签 \(app.name)")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}
