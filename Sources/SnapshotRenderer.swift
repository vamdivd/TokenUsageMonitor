import SwiftUI
import AppKit

/// Renders views offscreen to PNG so the UI can be reviewed without screen-recording permission.
@MainActor
enum SnapshotRenderer {
    static func render<V: View>(_ view: V, width: CGFloat, height: CGFloat?, dark: Bool, path: String) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        NSApplication.shared.appearance = appearance

        let root = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor))

        let host = NSHostingView(rootView: root)
        host.appearance = appearance
        let size = height == nil ? host.fittingSize : NSSize(width: width, height: height!)
        host.frame = NSRect(origin: .zero, size: size)

        let win = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        // Detach each hosting view before mutating the shared store for the next
        // scene. An ordered-out window can still receive SwiftUI table updates.
        win.isReleasedWhenClosed = false
        defer {
            win.contentView = nil
            win.close()
        }
        win.appearance = appearance
        win.contentView = host
        win.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        host.layoutSubtreeIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("wrote \(path) \(Int(size.width))x\(Int(size.height))")
    }

    private static func renderQuotaPanels(_ store: UsageStore, _ outDir: String) {
        let visible = QuotaDial.visible(store.quotaGroups, selecting: store.boardGooglePool, now: Date())
        guard let dial = visible.first else { return }
        let main = QuotaSlot(pool: dial.id, period: dial.weekly != nil ? .weekly : .fiveHours)
        let width = PopoverView.width
        let original = store.selectedTrend
        defer { store.selectedTrend = original }
        render(VStack(spacing: 0) {
            MenuBarLabel(store: store).padding(.vertical, 7)
            Divider()
            PopoverView(store: store)
        }, width: width, height: nil, dark: true, path: "\(outDir)/quota-menu.png")
        render(QuotaBoard(store: store, compact: true, inspection: main).padding(13).background(Palette.canvas),
               width: width, height: nil, dark: true, path: "\(outDir)/quota-inspect.png")
        for period in dial.group.periods {
            store.selectedTrend = QuotaSlot(pool: dial.id, period: period)
            render(QuotaBoard(store: store, compact: true).padding(13).background(Palette.canvas),
                   width: width, height: nil, dark: true, path: "\(outDir)/quota-trend-\(period.tag).png")
        }
        for group in store.quotaGroups where group.pool != .codex {
            let originalPool = store.preferredGooglePool
            store.boardGooglePool = group.pool
            store.selectedTrend = QuotaSlot(pool: group.pool, period: .weekly)
            render(QuotaBoard(store: store, compact: true).padding(13).background(Palette.canvas),
                   width: width, height: nil, dark: true, path: "\(outDir)/quota-trend-\(group.pool.rawValue).png")
            store.preferredGooglePool = originalPool
        }
        store.selectedTrend = main
        render(CurrentQuotas(store: store).padding(22).background(Palette.canvas),
               width: 703, height: nil, dark: false, path: "\(outDir)/quota-trend-small.png")
    }

    static func runQuota(outDir: String, withPeers: Bool) {
        NSApplication.shared.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let store = UsageStore(autoStart: false)
        let id = UserDefaults.standard.string(forKey: "syncDeviceId") ?? store.localDeviceId
        let peers = withPeers ? GistSyncService.loadCachedPeers(excludingDeviceId: id) : []
        store.loadSynchronously(simulatedPeers: peers)
        render(SettingsView(store: store), width: 550, height: nil, dark: true, path: "\(outDir)/quota-settings.png")
        render(SettingsView(store: store, initial: .data), width: 550, height: nil, dark: false,
               path: "\(outDir)/quota-data.png")
        renderQuotaPanels(store, outDir)
        if !store.quotaGroups.isEmpty {
            render(QuotaBoard(store: store, compact: true).padding(13).background(Palette.canvas),
                   width: PopoverView.width, height: nil, dark: true, path: "\(outDir)/quota-board.png")
        }
        render(CurrentQuotas(store: store).padding(22).background(Palette.canvas),
               width: 860, height: nil, dark: false, path: "\(outDir)/quota-overview.png")
        store.viewMode = .pro
        store.page = .quotaHistory
        render(DashboardView(store: store), width: 1220, height: 820, dark: false, path: "\(outDir)/progress-light.png")
        render(DashboardView(store: store), width: 1000, height: 660, dark: true, path: "\(outDir)/progress-dark.png")
        for (pool, period, dark) in [(QuotaPool.codex, QuotaPeriod.weekly, false), (.gemini, .fiveHours, true)] {
            store.historyPool = pool
            store.historyPeriod = period
            store.selectedCycleID = store.visibleCycles.first { $0.estimatedCapacity != nil }?.id
            let h = (pool == .codex ? 1120 : 650) + CGFloat(max(4, min(12, store.visibleCycles.count))) * 55
            render(QuotaHistoryPage(store: store), width: 955, height: h, dark: dark,
                   path: "\(outDir)/quota-\(pool.rawValue).png")
        }
        exit(0)
    }

    static func run(outDir: String) {
        NSApplication.shared.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let store = UsageStore(autoStart: false)
        store.loadSynchronously()

        // 1. Verify Default Simple View (Collapsed & Expanded Technical Details, Window & Popover, Light & Dark)
        precondition(store.viewMode == .simple, "Simple view must be the default mode")
        render(DashboardView(store: store), width: 1120, height: 820, dark: false, path: "\(outDir)/simple-window-light.png")
        render(DashboardView(store: store), width: 1120, height: 820, dark: true, path: "\(outDir)/simple-window-dark.png")
        render(SimpleDashboardView(store: store, includeExpandedPreview: true), width: 960, height: nil, dark: true,
               path: "\(outDir)/simple-expanded-session-dark.png")
        store.simpleListKind = .projects
        render(SimpleDashboardView(store: store, includeExpandedPreview: true), width: 960, height: nil, dark: false,
               path: "\(outDir)/simple-expanded-project-light.png")
        store.simpleListKind = .sessions
        render(PopoverView(store: store), width: PopoverView.width, height: nil, dark: true, path: "\(outDir)/simple-popover-dark.png")
        render(PopoverView(store: store), width: PopoverView.width, height: nil, dark: false, path: "\(outDir)/simple-popover-light.png")
        render(CostMethodologyPopoverView(), width: 360, height: nil, dark: false, path: "\(outDir)/cost-methodology-light.png")

        // 2. Switch to Pro View and verify every Pro feature & page remains intact
        store.toggleViewMode()
        precondition(store.viewMode == .pro, "One-click switch enters Pro view")
        renderQuotaPanels(store, outDir)

        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            render(PopoverView(store: store), width: PopoverView.width, height: nil, dark: dark, path: "\(outDir)/popover-\(tag).png")
            store.page = .overview
            render(OverviewContent(store: store).padding(22).background(Palette.canvas), width: 1010, height: nil, dark: dark, path: "\(outDir)/overview-\(tag).png")
        }

        render(PopoverView(store: store, usage: true), width: PopoverView.width, height: nil, dark: true,
               path: "\(outDir)/popover-trend.png")
        if store.monitorPartnerQuota {
            store.boardGooglePool = .partner
            render(CurrentQuotas(store: store).padding(22).background(Palette.canvas),
                   width: 695, height: nil, dark: true, path: "\(outDir)/quotas-partner-small.png")
            store.selectedTrend = QuotaSlot(pool: .partner, period: .weekly)
            render(CurrentQuotas(store: store).padding(22).background(Palette.canvas),
                   width: 695, height: nil, dark: true, path: "\(outDir)/quotas-partner-trend-small.png")
            store.historyPool = .partner
            store.setPartnerMonitoring(false)
            render(QuotaBoard(store: store, compact: true).padding(13).background(Palette.canvas),
                   width: PopoverView.width, height: nil, dark: true, path: "\(outDir)/quota-gemini-only.png")
            store.setPartnerMonitoring(true)
            store.loadSynchronously()
            store.historyPool = .codex
            store.selectedTrend = nil
            store.preferredGooglePool = nil
        }

        // Built-in fixture with a weekly-only Codex plan and two resets on the same date.
        let overlapping = UsageStore(autoStart: false)
        overlapping.overview = .placeholder
        overlapping.boardGooglePool = .gemini
        render(QuotaBoard(store: overlapping, compact: true).padding(13).background(Palette.canvas),
               width: PopoverView.width, height: nil, dark: true, path: "\(outDir)/quotas-same-day.png")

        // Render Today (`今日`) 24-hour intraday Overview with Peak Hour Pinned (verifies non-overlapping side tooltip & pinned header button!)
        store.daysWindow = .d1
        store.reaggregateSynchronously()
        if let peakH = store.snapshot?.hourly.max(by: { $0.total < $1.total }), peakH.total > 0 {
            store.pinnedHour = peakH.hour
            store.latchedHour = peakH.hour
        }
        render(OverviewContent(store: store).padding(22).background(Palette.canvas), width: 1010, height: nil, dark: true, path: "\(outDir)/overview-today-dark.png")
        store.clearAllChartSelections()
        store.daysWindow = .d30
        store.providerFilter = .antigravity
        store.reaggregateSynchronously()
        render(OverviewContent(store: store).padding(22).background(Palette.canvas), width: 1010, height: nil, dark: true, path: "\(outDir)/overview-google-dark.png")
        store.providerFilter = .all
        store.reaggregateSynchronously()

        render(DashboardView(store: store), width: 1220, height: 820, dark: true, path: "\(outDir)/window-dark.png")
        render(DashboardView(store: store), width: 1220, height: 820, dark: false, path: "\(outDir)/window-light.png")
        render(CurrentQuotas(store: store, expanded: true).padding(22).background(Palette.canvas),
               width: 725, height: nil, dark: false, path: "\(outDir)/quotas-expanded.png")
        store.popoverPane = .projects
        render(PopoverView(store: store, usage: true), width: PopoverView.width, height: nil, dark: false, path: "\(outDir)/popover-projects.png")
        store.popoverPane = .sources
        render(PopoverView(store: store, usage: true), width: PopoverView.width, height: nil, dark: true, path: "\(outDir)/popover-sources.png")
        store.popoverPane = .trend
        store.page = .quotaHistory
        render(DashboardView(store: store), width: 1000, height: 660, dark: false, path: "\(outDir)/history-small.png")
        render(DashboardView(store: store), width: 1220, height: 820, dark: true, path: "\(outDir)/history-dark.png")
        if let cycle = store.visibleCycles.first {
            render(ProgressComparisonCard(report: ProgressComparison(cycle: cycle, history: store.visibleCycles),
                        signal: store.progressSignals.first { $0.cycle.id == cycle.id }, threshold: store.progressThreshold,
                        excludeCache: true, all: true, details: true).padding(22).background(Palette.canvas),
                   width: 725, height: nil, dark: false, path: "\(outDir)/progress-detail.png")
        }
        store.historyPeriod = .fiveHours
        render(DashboardView(store: store), width: 1220, height: 820, dark: false, path: "\(outDir)/history-hours.png")
        store.historyPeriod = .weekly
        store.page = .overview
        render(DashboardView(store: store), width: 1000, height: 660, dark: false, path: "\(outDir)/window-small.png")
        store.search = "monitor-snapshot-no-match-\(UUID().uuidString)"
        store.reaggregateSynchronously()
        render(DashboardView(store: store), width: 1000, height: 660, dark: false, path: "\(outDir)/window-empty.png")
        store.search = ""
        store.reaggregateSynchronously()
        render(ProjectsPage(store: store), width: 1010, height: 620, dark: false, path: "\(outDir)/projects-light.png")
        render(SessionsPage(store: store), width: 1010, height: 620, dark: true, path: "\(outDir)/sessions-dark.png")

        render(ProjectsPage(store: store), width: 725, height: 460, dark: true, path: "\(outDir)/projects-small.png")
        render(ModelsPage(store: store), width: 725, height: 380, dark: false, path: "\(outDir)/models-small.png")
        render(SessionsPage(store: store), width: 725, height: 490, dark: true, path: "\(outDir)/sessions-small.png")

        // Render Session Context-Bloat Inspector Drawer open on a rich local multi-step session
        if let richSession = store.snapshot?.sessions.filter({ $0.isLocalDevice && $0.calls >= 15 }).max(by: { $0.peakContextTokens < $1.peakContextTokens })
            ?? store.snapshot?.sessions.filter({ $0.calls >= 15 }).max(by: { $0.peakContextTokens < $1.peakContextTokens })
            ?? store.snapshot?.sessions.first {
            store.projectFilter = richSession.project
            store.hideAutomatedSessions = true
            store.reaggregateSynchronously()
            store.selectedSessionId = richSession.id
            render(SessionsPage(store: store), width: 960, height: 640, dark: true, path: "\(outDir)/sessions-inspector-dark.png")
            render(SessionsPage(store: store), width: 725, height: 600, dark: false, path: "\(outDir)/sessions-inspector-small.png")
            store.selectedSessionId = nil
            store.projectFilter = nil
            store.hideAutomatedSessions = false
            store.reaggregateSynchronously()
        }

        render(ModelsPage(store: store), width: 1010, height: 360, dark: false, path: "\(outDir)/models-light.png")
        render(SettingsView(store: store), width: 550, height: nil, dark: false, path: "\(outDir)/settings-light.png")
        render(SettingsView(store: store), width: 550, height: nil, dark: true, path: "\(outDir)/settings-dark.png")

        render(SettingsView(store: store, initial: .sync), width: 550, height: nil, dark: false, path: "\(outDir)/settings-sync.png")
        render(SettingsView(store: store, initial: .data), width: 550, height: nil, dark: false, path: "\(outDir)/settings-data.png")

        // Also render an in-memory multi-device preview (never persisted to disk) to verify sidebar device filter & 3-segment quota ring
        let nowEp = Date().timeIntervalSince1970
        let hourEp = Int64(floor(nowEp / 3600.0)) * 3600 - 7200
        let mockSessions: [SyncedSessionSummary] = (0..<14).map { idx -> SyncedSessionSummary in
            let isCx = idx < 8
            let isClaude = idx >= 12
            let isPartner = idx >= 10 && idx < 12
            let mockProvider = isCx ? "codex" : (isClaude ? "claude" : "antigravity")
            let mockTag = isCx ? "codex" : (isClaude ? "claude-code" : "agy-desktop")
            let mockModel: String = {
                if isCx { return "gpt-6.3-astra" }
                if isClaude { return "claude-sonnet-4" }
                return isPartner ? "claude-sonnet-5-5" : "gemini-4-carbon-high"
            }()
            let bucket = SyncedHourBucket(
                hourEpoch: hourEp - Int64((idx % 3) * 3600),
                model: mockModel,
                calls: isCx ? 25 : 8,
                uncachedInput: isCx ? 180_000 : 35_000,
                cacheRead: isCx ? 13_800_000 : 1_200_000,
                cacheWrite: isClaude ? 45_000 : 0,
                output: isCx ? 42_000 : 18_000,
                reasoning: isCx ? 8_000 : 0
            )
            return SyncedSessionSummary(
                provider: mockProvider,
                sourceTag: mockTag,
                sessionId: "peer-mock-\(idx)",
                title: "Remote Session Demo #\(idx + 1)",
                project: "demo-workspace",
                projectPath: "~/Projects/demo-workspace",
                gitBranch: "main",
                isSubagent: false,
                peakContextTokens: 210_000,
                contextWindow: isCx ? 272_000 : (isClaude ? 200_000 : 1_000_000),
                updatedAtEpoch: nowEp - Double(idx * 1200),
                hourlyBuckets: [bucket]
            )
        }
        let mockPeer = DeviceSyncSnapshot(
            schemaVersion: 1,
            deviceId: "office01",
            deviceName: "Work-Mac-Studio",
            platform: "macOS",
            exportedAtEpoch: nowEp,
            rateLimit: nil,
            sessions: mockSessions
        )
        let multiStore = UsageStore(autoStart: false)
        multiStore.viewMode = .pro
        multiStore.deviceAliases = ["office01": "工位 Mac"]
        multiStore.loadSynchronously(simulatedPeers: [mockPeer])
        render(SettingsView(store: multiStore, previewConnected: true, initial: .sync), width: 550, height: nil, dark: true, path: "\(outDir)/settings-connected-dark.png")
        render(DashboardView(store: multiStore), width: 1220, height: 820, dark: true, path: "\(outDir)/window-multidevice-dark.png")

        // Preview a verified download without any network or filesystem side effects.
        multiStore.availableUpdate = GitHubRelease(version: "1.17.0", assetID: 1, size: 5_000_000,
                                                  sha256: String(repeating: "a", count: 64))
        multiStore.updateStatusText = "v1.17.0 已下载并通过校验"
        render(SettingsView(store: multiStore, initial: .sync), width: 550, height: nil, dark: false,
               path: "\(outDir)/settings-release.png")
        render(PopoverView(store: multiStore), width: PopoverView.width, height: nil, dark: true, path: "\(outDir)/popover-update-dark.png")

        // 3. Verify switching back from Pro View to Simple View cleanly
        store.toggleViewMode()
        precondition(store.viewMode == .simple, "One-click switch returns to Simple view")
        exit(0)
    }
}
