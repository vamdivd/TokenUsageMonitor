import SwiftUI
import AppKit
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        let d = UserDefaults.standard
        let isBackground = CommandLine.arguments.contains("--background")
        let mode = DockVisibilityMode(rawValue: d.string(forKey: "dockVisibilityMode") ?? "") ?? .smart
        switch mode {
        case .always:
            NSApp.setActivationPolicy(.regular)
        case .menuBarOnly:
            NSApp.setActivationPolicy(.accessory)
        case .smart:
            NSApp.setActivationPolicy(isBackground ? .accessory : .regular)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleURL.pathExtension == "app" {
            UNUserNotificationCenter.current().delegate = self
        }
        if CommandLine.arguments.contains("--background") {
            DispatchQueue.main.async {
                for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("dashboard") == true {
                    w.close()
                }
                UsageStore.shared.applyActivationPolicy()
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let pool = (info["progressPool"] as? String).flatMap(QuotaPool.init(rawValue:))
        let period = (info["progressPeriod"] as? Int).flatMap(QuotaPeriod.init(rawValue:))
        let reset = info["progressReset"] as? Double
        let pacePool = (info["pacePool"] as? String).flatMap(QuotaPool.init(rawValue:))
        let pacePeriod = (info["pacePeriod"] as? Int).flatMap(QuotaPeriod.init(rawValue:))
        Task { @MainActor in
            if let pacePool, let pacePeriod {
                UsageStore.shared.showTrend(QuotaSlot(pool: pacePool, period: pacePeriod), openWindow: true)
            } else if let pool, let period, let reset {
                UsageStore.shared.openProgress(pool: pool, period: period,
                    reset: Date(timeIntervalSince1970: reset), openWindow: true)
            } else {
                UsageStore.shared.openDashboard()
            }
        }
        completionHandler()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { UsageStore.shared.openDashboard() }
        return true
    }
}

struct TokenUsageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = UsageStore.shared

    var body: some Scene {
        Window("Token 用量", id: "dashboard") {
            DashboardView(store: store)
                .frame(minWidth: 1000, minHeight: 660)
        }
        .defaultSize(width: 1220, height: 820)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("前往") {
                Button(store.viewMode == .simple ? "切换到专业视图" : "切换到简洁视图") {
                    store.toggleViewMode()
                    store.openDashboard()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
                ForEach(Array(SidebarPage.allCases.enumerated()), id: \.element) { index, page in
                    Button(page.title) {
                        store.viewMode = .pro
                        store.page = page
                        store.openDashboard()
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                }
            }
            CommandGroup(after: .toolbar) {
                Button("刷新数据") { store.refreshAndSync() }
                    .keyboardShortcut("r")
                Divider()
                Button("导出当前视图 JSON…") { store.exportData(.json) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("导出会话明细 CSV…") { store.exportData(.sessionsCSV) }
                Button("复制 Markdown 统计摘要") { store.copyMarkdownSummary() }
                    .keyboardShortcut("c", modifiers: [.command, .option])
            }
        }

        Window("设置", id: "settings-window") {
            SettingsView(store: store)
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            PopoverView(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store)
        }
    }
}

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments

        if args.contains("--quota-history") {
            let engine = UsageCollectorEngine()
            let local = engine.scan()
            let id = UserDefaults.standard.string(forKey: "syncDeviceId") ?? "local"
            let peers = args.contains("--with-cached-peers") ? GistSyncService.loadCachedPeers(excludingDeviceId: id) : []
            let merged = engine.mergeWithPeers(localScan: local, localDeviceId: id, localDeviceName: "本机", peers: peers)
            do {
                let data = try QuotaHistory.export(QuotaHistory.cycles(local: local, merged: merged))
                FileHandle.standardOutput.write(data)
                print()
            } catch {
                fputs("额度历史导出失败。\n", stderr)
                exit(1)
            }
            return
        }

        if args.contains("--verify-cli") {
            let engine = UsageCollectorEngine()
            let scan1 = engine.scan()
            let s = engine.aggregate(scan1, daysWindow: .d30, providerFilter: .all, search: "")
            let scan2 = engine.scan()
            func currentPercent(_ snapshot: RateLimitSnapshot?, _ value: RateLimitWindowInfo?) -> Double {
                guard let snapshot, let value,
                      ReadingAge(window: value, observedAt: value.observedAt ?? snapshot.observedAt, now: Date()) == .fresh
                else { return -1 }
                return value.usedPercent
            }
            let out: [String: Any] = [
                "matched_sessions": s.matchedSessions,
                "scan_cached_files": scan1.statistics.cached,
                "scan_resumed_files": scan1.statistics.resumed,
                "scan_reparsed_files": scan1.statistics.parsed,
                "scan_unreadable_files": scan1.statistics.unreadable,
                "cache_write_failed": scan1.statistics.diskWriteFailed,
                "rescan_cached_files": scan2.statistics.cached,
                "scan_ms": (scan1.elapsedMs * 10).rounded() / 10,
                "rescan_ms": (scan2.elapsedMs * 10).rounded() / 10,
                "total_tokens_30d": s.summary.totalTokens,
                "calls_30d": s.summary.calls,
                "codex_tokens_30d": s.codexBucket.totalTokens,
                "agy_tokens_30d": s.agyBucket.totalTokens,
                "claude_tokens_30d": s.claudeBucket.totalTokens,
                "gemini_cli_tokens_30d": s.geminiCLIBucket.totalTokens,
                "cache_hit_rate": (s.summary.cacheHitRate * 100).rounded() / 100,
                "today_tokens": s.today.totalTokens,
                "quota_pct": currentPercent(s.rateLimit, s.rateLimit?.primary),
                "quota_local_pct": ((s.quotaEstimate?.localUsedPercent ?? -1) * 10).rounded() / 10,
                "quota_other_pct": ((s.quotaEstimate?.otherUsedPercent ?? -1) * 10).rounded() / 10,
                "quota_local_tokens": s.quotaEstimate?.localExactTokens ?? -1,
                "quota_other_est_tokens": s.quotaEstimate?.otherEstimatedTokens ?? -1,
                "quota_rem_est_tokens": s.quotaEstimate?.remainingEstimatedTokens ?? -1,
                "quota_tok_per_pct": s.quotaEstimate?.tokensPerPercent ?? -1,
                "agy_gemini_5h_pct": ((currentPercent(s.agyRateLimit, s.agyRateLimit?.primary)) * 10).rounded() / 10,
                "agy_gemini_5h_local_tokens": s.agyQuotaEstimate?.localExactTokens ?? -1,
                "agy_gemini_week_pct": ((currentPercent(s.agyRateLimit, s.agyRateLimit?.secondary)) * 10).rounded() / 10,
                "agy_gemini_week_local_tokens": s.agyWeeklyQuotaEstimate?.localExactTokens ?? -1,
                "agy_partner_5h_pct": ((currentPercent(s.agyPartnerRateLimit, s.agyPartnerRateLimit?.primary)) * 10).rounded() / 10,
                "agy_partner_5h_local_tokens": s.agyPartnerQuotaEstimate?.localExactTokens ?? -1,
                "agy_partner_week_pct": ((currentPercent(s.agyPartnerRateLimit, s.agyPartnerRateLimit?.secondary)) * 10).rounded() / 10,
                "agy_partner_week_local_tokens": s.agyPartnerWeeklyEstimate?.localExactTokens ?? -1,
                "agy_plan": s.agyRateLimit?.planType ?? "none"
            ]
            if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                print(String(data: data, encoding: .utf8) ?? "")
            }
            return
        }

        if let i = args.firstIndex(of: "--snapshot-quota"), i + 1 < args.count {
            MainActor.assumeIsolated {
                SnapshotRenderer.runQuota(outDir: args[i + 1], withPeers: args.contains("--with-cached-peers"))
            }
            return
        }

        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let dir = args[i + 1]
            MainActor.assumeIsolated { SnapshotRenderer.run(outDir: dir) }
            return
        }

        TokenUsageApp.main()
    }
}
