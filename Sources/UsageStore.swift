import AppKit
import Combine
import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class UsageStore: ObservableObject {
    static let shared = UsageStore(autoStart: true)

    /// Global numbers for the menu bar panel: all providers, all synced devices, 30 days, no search.
    @Published var overview: DashboardSnapshot?
    /// Dashboard numbers honoring the filters below.
    @Published var snapshot: DashboardSnapshot?
    @Published var isRefreshing = false
    @Published private(set) var todayCodexSpeed: SpeedTotals?
    @Published var quotaCycles: [QuotaCycle] = []
    @Published private(set) var quotaTraces: [QuotaSlot: QuotaTrace] = [:]
    @Published var selectedTrend: QuotaSlot?

    @Published var monitorClaudeCode: Bool = ExtraSourcePreference.claudeEnabled {
        didSet {
            guard monitorClaudeCode != oldValue else { return }
            engine.monitorClaudeCode = monitorClaudeCode
            if liveMode { ExtraSourcePreference.claudeEnabled = monitorClaudeCode }
            if !monitorClaudeCode && providerFilter == .claude { providerFilter = .all }
            quotaPreferenceRevision &+= 1
            if liveMode { refresh() }
        }
    }

    @Published var monitorGeminiCLI: Bool = ExtraSourcePreference.geminiCLIEnabled {
        didSet {
            guard monitorGeminiCLI != oldValue else { return }
            engine.monitorGeminiCLI = monitorGeminiCLI
            if liveMode { ExtraSourcePreference.geminiCLIEnabled = monitorGeminiCLI }
            if !monitorGeminiCLI && providerFilter == .geminiCLI { providerFilter = .all }
            quotaPreferenceRevision &+= 1
            if liveMode { refresh() }
        }
    }

    @Published private(set) var monitorPartnerQuota = PartnerQuotaPreference.enabled {
        didSet {
            guard monitorPartnerQuota != oldValue else { return }
            engine.monitorPartnerQuota = monitorPartnerQuota
            quotaPreferenceRevision &+= 1
            mergeRevision &+= 1
            if !monitorPartnerQuota {
                // Remove disabled selections and warnings immediately, even during a scan.
                if preferredGooglePool == .partner { preferredGooglePool = nil }
                let hasGemini = overview?.agyRateLimit != nil
                if let slot = selectedTrend, slot.pool == .partner {
                    selectedTrend = hasGemini ? QuotaSlot(pool: .gemini, period: slot.period) : nil
                }
                if historyPool == .partner { historyPool = hasGemini ? .gemini : .codex }
                quotaCycles.removeAll { $0.pool == .partner }
                quotaTraces = quotaTraces.filter { $0.key.pool != .partner }
                progressSignals.removeAll { $0.cycle.pool == .partner }
            }
            if liveMode { refresh() }
        }
    }

    func setPartnerMonitoring(_ enabled: Bool) {
        guard enabled != monitorPartnerQuota else { return }
        if liveMode {
            if gistId.isEmpty {
                PartnerQuotaPreference.enabled = enabled
            } else {
                let edit = PartnerQuotaChange.edit(enabled, after: PartnerQuotaPreference.change(for: gistId))
                PartnerQuotaPreference.save(edit, for: gistId)
            }
        }
        monitorPartnerQuota = enabled
        if liveMode && gistSyncEnabled && isGitHubConnected {
            if isSyncingGist { pendingSync = true }
            else { syncGistNow(silent: true) }
        }
    }

    private func applyPartnerChange(_ change: PartnerQuotaChange?, revision: Int) {
        // A switch flipped during this request is already queued for a new sync.
        guard revision == quotaPreferenceRevision else {
            pendingSync = true
            return
        }
        PartnerQuotaPreference.save(change, for: gistId)
        if let change { monitorPartnerQuota = change.enabled }
    }

    var monitoredPools: [QuotaPool] {
        QuotaPool.allCases.filter { monitorPartnerQuota || $0 != .partner }
    }

    func showTrend(_ slot: QuotaSlot, openWindow: Bool = false) {
        guard monitoredPools.contains(slot.pool) else { return }
        if slot.pool != .codex, boardGooglePool != slot.pool { boardGooglePool = slot.pool }
        selectedTrend = slot
        if openWindow {
            viewMode = .pro
            page = .overview
            openDashboard()
        }
    }
    var quotaStatuses: [QuotaStatus] {
        QuotaStatus.prioritized(groups: quotaGroups, traces: quotaTraces)
    }
    var proHistory: Bool { historyPool == .codex && overview?.rateLimit?.isCodexPro == true }
    var historyPeriods: [QuotaPeriod] {
        if proHistory && !quotaCycles.contains(where: { $0.pool == .codex && $0.period == .fiveHours }) {
            return [.weekly]
        }
        return QuotaPeriod.allCases
    }
    @Published var historyPool: QuotaPool = .codex {
        didSet {
            selectedCycleID = nil
            if proHistory { historyPeriod = .weekly }
            else if !quotaCycles.contains(where: { $0.pool == historyPool && $0.period == historyPeriod }),
               let available = quotaCycles.first(where: { $0.pool == historyPool }) {
                historyPeriod = available.period
            }
        }
    }
    @Published var historyPeriod: QuotaPeriod = .weekly { didSet { selectedCycleID = nil } }
    @Published var selectedCycleID: String?
    var quotaGroups: [QuotaGroup] {
        guard let overview else { return [] }
        return QuotaGroup.available(overview, cycles: quotaCycles).filter { monitorPartnerQuota || $0.pool != .partner }
    }
    var visibleCycles: [QuotaCycle] {
        quotaCycles.filter { $0.pool == historyPool && $0.period == historyPeriod }
    }
    private var quotaPreferenceRevision = 0
    private var mergeRevision = 0
    private var filterRevision = 0
    private var pendingSync = false

    @Published var providerFilter: ProviderFilter = .all { didSet { reaggregate() } }
    @Published var deviceFilter: String = "all" { didSet { reaggregate() } }
    @Published var daysWindow: DaysWindow = .d30 {
        didSet {
            clearAllChartSelections()
            reaggregate()
        }
    }
    @Published var projectFilter: String? = nil { didSet { reaggregate() } }
    @Published var branchFilter: String? = nil { didSet { reaggregate() } }
    @Published var dayFilter: Date? = nil { didSet { reaggregate() } }
    @Published var hourFilter: Int? = nil { didSet { reaggregate() } }
    @Published var modelFilter: String? = nil { didSet { reaggregate() } }
    @Published var hideAutomatedSessions: Bool {
        didSet {
            if liveMode { UserDefaults.standard.set(hideAutomatedSessions, forKey: "hideAutomatedSessions") }
            reaggregate()
        }
    }
    @Published var search: String = "" { didSet { scheduleSearch() } }

    // UI state shared by windows and the menu bar.
    @Published var viewMode: ViewMode {
        didSet {
            guard viewMode != oldValue else { return }
            if liveMode { viewMode.save() }
        }
    }
    @Published var simpleListKind: SimpleListKind = .sessions
    @Published var simpleTrendScope: SimpleTrendScope = .weekDaily
    @Published var page: SidebarPage? = .overview
    @Published var chartMode: ChartStackMode = .provider
    @Published var preferredGooglePool: QuotaPool?
    var boardGooglePool: QuotaPool {
        get { preferredGooglePool ?? quotaStatuses.first { $0.id.pool != .codex }?.id.pool ?? .gemini }
        set { preferredGooglePool = newValue }
    }
    @Published var popoverPane: PopoverPane = .trend
    @Published var popoverProjectScope: PopoverProjectScope = .today
    @Published var popoverTrendScope: PopoverTrendScope = .todayHourly {
        didSet {
            popoverPinnedDay = nil
            popoverHoveredDay = nil
            popoverLatchedDay = nil
            popoverPinnedHour = nil
            popoverHoveredHour = nil
            popoverLatchedHour = nil
        }
    }
    @Published var pinnedDay: Date?
    @Published var hoveredDay: Date?
    @Published var latchedDay: Date?
    @Published var pinnedHour: Int?
    @Published var hoveredHour: Int?
    @Published var latchedHour: Int?
    @Published var isHoveringChartTooltip: Bool = false
    @Published var popoverPinnedDay: Date?
    @Published var popoverHoveredDay: Date?
    @Published var popoverLatchedDay: Date?
    @Published var popoverPinnedHour: Int?
    @Published var popoverHoveredHour: Int?
    @Published var popoverLatchedHour: Int?

    private var lastChartHoverPoint: CGPoint?
    private var chartHoverSettleTask: Task<Void, Never>?
    private var lastPopoverHoverPoint: CGPoint?
    private var popoverHoverSettleTask: Task<Void, Never>?
    @Published var selectedSessionId: String? = nil
    @Published var projectSort: [KeyPathComparator<ProjectRow>] = [KeyPathComparator(\ProjectRow.totalTokens, order: .reverse)]
    @Published var sessionSort: [KeyPathComparator<SessionRow>] = [KeyPathComparator(\SessionRow.updatedAt, order: .reverse)]
    @Published var modelSort: [KeyPathComparator<ModelRow>] = [KeyPathComparator(\ModelRow.totalTokens, order: .reverse)]

    @Published var quotaNotificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(quotaNotificationsEnabled, forKey: "quotaNotificationsEnabled")
            if quotaNotificationsEnabled { requestNotificationPermissionIfNeeded() }
        }
    }
    @Published var paceNotificationsEnabled: Bool {
        didSet {
            if liveMode {
                UserDefaults.standard.set(paceNotificationsEnabled, forKey: "paceNotificationsEnabled")
                if paceNotificationsEnabled { requestNotificationPermissionIfNeeded() }
            }
        }
    }
    @Published var progressNotificationsEnabled: Bool {
        didSet {
            if liveMode {
                UserDefaults.standard.set(progressNotificationsEnabled, forKey: "progressNotificationsEnabled")
                if progressNotificationsEnabled { requestNotificationPermissionIfNeeded() }
            }
            updateProgressSignals()
        }
    }
    @Published var progressThreshold: Int {
        didSet {
            if liveMode { UserDefaults.standard.set(progressThreshold, forKey: "progressThreshold") }
            updateProgressSignals()
        }
    }
    @Published private(set) var progressSignals: [ProgressSignal] = []
    @Published private(set) var notificationWarning: String?
    @Published private(set) var progressJump = 0
    private var notifyingWindows = Set<String>()
    private var nextNotificationAttempt: [String: Date] = [:]

    @Published var globalHotkeyEnabled: Bool {
        didSet {
            UserDefaults.standard.set(globalHotkeyEnabled, forKey: "globalHotkeyEnabled")
            configureGlobalHotkeyIfLive()
        }
    }
    @Published var dockMode: DockVisibilityMode {
        didSet {
            UserDefaults.standard.set(dockMode.rawValue, forKey: "dockVisibilityMode")
            applyActivationPolicy()
        }
    }

    @Published var menuBarStyle: MenuBarDisplayStyle {
        didSet { UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "menuBarStyle") }
    }
    @Published var refreshIntervalSeconds: Int {
        didSet {
            UserDefaults.standard.set(refreshIntervalSeconds, forKey: "refreshIntervalSeconds")
            restartTimer()
        }
    }
    @Published var codexPollingEnabled: Bool {
        didSet {
            guard liveMode else { return }
            UserDefaults.standard.set(codexPollingEnabled, forKey: "codexPollingEnabled")
            startCodexTimer()
        }
    }
    @Published private(set) var readingCodexQuota = false
    @Published private(set) var codexQueryStatus = "等待首次查询"
    private var codexTimer: Timer?
    private var codexPolling = CodexQuotaPolling()
    private var pendingQuotaScan = false
    @Published var launchAtLogin = false

    // MARK: Multi-Device GitHub Secret Gist Sync State
    let localDeviceId: String
    @Published var localDeviceName: String {
        didSet {
            UserDefaults.standard.set(localDeviceName, forKey: "syncDeviceName")
            rebuildMergedScanAndAggregate()
        }
    }
    @Published var gistSyncEnabled: Bool {
        didSet {
            UserDefaults.standard.set(gistSyncEnabled, forKey: "gistSyncEnabled")
            if !gistSyncEnabled { resumeLocalMonitoringIfNeeded() }
            rebuildMergedScanAndAggregate()
            if gistSyncEnabled {
                triggerAutoGistSyncIfNeeded(force: true)
            }
        }
    }
    @Published var gistId: String {
        didSet {
            let clean = GistSyncService.normalizeGistId(gistId)
            if clean != gistId {
                gistId = clean
                return
            }
            UserDefaults.standard.set(clean, forKey: "syncGistId")
        }
    }
    @Published var githubToken: String {
        didSet {
            LocalTokenStore.saveToken(githubToken)
        }
    }
    @Published var githubUsername: String {
        didSet {
            UserDefaults.standard.set(githubUsername, forKey: "syncGithubUsername")
        }
    }
    @Published var awaitingBrowserToken = false
    @Published var showAdvancedGistOptions = false
    @Published var manualTokenDraft = ""
    @Published var isSyncingGist = false
    @Published var lastGistSyncDate: Date?
    @Published var gistStatusText: String = ""
    @Published var gistStatusIsError = false
    @Published var syncedPeerCount: Int = 0

    // MARK: Public GitHub Releases (independent of the private sync ledger)
    private let updater = AppUpdater()
    private var releaseTimer: Timer?
    private var lastUpdateCheck: Date?
    @Published var availableUpdate: GitHubRelease?
    @Published var isCheckingUpdate = false
    @Published var isUpdatingApp = false
    @Published var updateStatusText: String = ""
    @Published var updateStatusIsError = false
    @Published var upgradedToastVersion: String? = nil

    // MARK: Cloud-Synced Peer Device Aliasing & Management
    @Published var deviceAliases: [String: String] = [:]
    @Published var editingAliasDeviceId: String? = nil
    @Published var aliasDraftText: String = ""
    @Published var confirmingDeleteDeviceId: String? = nil

    var isGitHubConnected: Bool {
        !githubToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !gistId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var openDashboardAction: (() -> Void)?
    var openSettingsAction: (() -> Void)?
    var dismissPopoverAction: (() -> Void)?
    weak var menuBarPopoverWindow: NSWindow?

    private let engine = UsageCollectorEngine()
    private let worker = DispatchQueue(label: "token-usage-monitor.worker", qos: .userInitiated)
    private var rawLocalScan: ScanResult?
    var lastScanSummary: String {
        guard let raw = rawLocalScan else { return "等待首次扫描" }
        return "\(raw.statistics.summary) · \(Int(raw.elapsedMs.rounded())) ms"
    }
    private var lastMergedScan: ScanResult?
    private var cachedPeers: [DeviceSyncSnapshot] = []
    private var timer: Timer?
    private var gistTimer: Timer?
    private var agyCliTimer: Timer?
    private var isRefreshingAgyCli = false
    private var searchWork: DispatchWorkItem?
    private var appActiveObserver: NSObjectProtocol?
    private var winOpenObserver: NSObjectProtocol?
    private var winCloseObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var isSystemSleeping = false
    private let liveMode: Bool
    private var baselinePasteboardCount: Int = 0
    private var awaitingSince: Date?

    private static let launchAgentLabel = "com.growthos.token-usage-monitor"
    private static var launchAgentURL: URL {
        URL(fileURLWithPath: NSString(string: "~/Library/LaunchAgents/\(launchAgentLabel).plist").expandingTildeInPath)
    }

    init(autoStart: Bool) {
        self.liveMode = autoStart
        // Offscreen rendering must not create device identities or persist preview settings.
        let d = autoStart ? UserDefaults.standard : UserDefaults(suiteName: "com.growthos.token-usage-monitor.preview")!
        let devId = autoStart ? GistSyncService.defaultDeviceId() : "preview"
        self.localDeviceId = devId
        self.localDeviceName = autoStart ? GistSyncService.defaultDeviceName() : "本机"
        self.gistSyncEnabled = d.bool(forKey: "gistSyncEnabled")
        self.gistId = d.string(forKey: "syncGistId") ?? ""
        self.githubToken = autoStart ? LocalTokenStore.loadToken() : ""
        self.githubUsername = d.string(forKey: "syncGithubUsername") ?? ""
        self.viewMode = ViewMode.load(from: d)
        let savedEpoch = d.double(forKey: "lastGistSyncEpoch")
        if savedEpoch > 0 {
            self.lastGistSyncDate = Date(timeIntervalSince1970: savedEpoch)
        }

        hideAutomatedSessions = d.bool(forKey: "hideAutomatedSessions")
        let quotaAlerts = d.object(forKey: "quotaNotificationsEnabled") == nil ? true : d.bool(forKey: "quotaNotificationsEnabled")
        quotaNotificationsEnabled = quotaAlerts
        paceNotificationsEnabled = d.object(forKey: "paceNotificationsEnabled") == nil
            ? quotaAlerts : d.bool(forKey: "paceNotificationsEnabled")
        progressNotificationsEnabled = d.object(forKey: "progressNotificationsEnabled") == nil
            ? true : d.bool(forKey: "progressNotificationsEnabled")
        let percent = d.integer(forKey: "progressThreshold")
        progressThreshold = ProgressComparison.thresholds.contains(percent) ? percent : ProgressComparison.defaultThreshold
        globalHotkeyEnabled = d.object(forKey: "globalHotkeyEnabled") == nil ? true : d.bool(forKey: "globalHotkeyEnabled")
        if let rawDock = d.string(forKey: "dockVisibilityMode"), let parsedDock = DockVisibilityMode(rawValue: rawDock) {
            dockMode = parsedDock
        } else if let legacyDock = d.object(forKey: "showDockIcon") as? Bool {
            dockMode = legacyDock ? .smart : .menuBarOnly
        } else {
            dockMode = .smart
        }
        if let savedAliases = d.dictionary(forKey: "deviceAliasesDict") as? [String: String] {
            deviceAliases = savedAliases
        }
        menuBarStyle = MenuBarDisplayStyle(rawValue: d.string(forKey: "menuBarStyle") ?? "") ?? .compactGauge
        let iv = d.integer(forKey: "refreshIntervalSeconds")
        refreshIntervalSeconds = iv > 0 ? iv : 30
        codexPollingEnabled = d.object(forKey: "codexPollingEnabled") as? Bool ?? true
        launchAtLogin = FileManager.default.fileExists(atPath: Self.launchAgentURL.path)

        let loadedPeers = autoStart ? GistSyncService.loadCachedPeers(excludingDeviceId: devId) : []
        self.cachedPeers = loadedPeers
        self.syncedPeerCount = loadedPeers.count
        if let cached = CodexQuotaCache().load() {
            codexQueryStatus = "上次成功 " + Formatters.dateTimeShort.string(from: cached.observedAt)
        }

        if autoStart {
            if gistSyncEnabled && isGitHubConnected {
                // An upgraded Mac must not collect or notify for a default-on pool
                // while it is waiting to learn the existing ledger's preference.
                if !PartnerQuotaPreference.hasChecked(gistId) { engine.monitorPartnerQuota = false }
                pendingSync = true
            }
            checkPostUpgradeToast(defaults: d)
            configureGlobalHotkeyIfLive()
            registerWindowLifecycleObservers()
            if quotaNotificationsEnabled || paceNotificationsEnabled || progressNotificationsEnabled { requestNotificationPermissionIfNeeded() }
            refresh()
            restartTimer()
            startCodexTimer()
            scheduleReleaseCheck()
            startGistTimer()
            startAgyCliQuotaTimer()
            registerAppActivationObserver()
            registerSleepWakeObservers()
        }
    }

    private func checkPostUpgradeToast(defaults d: UserDefaults) {
        let curVer = AppUpdater.currentVersion
        let prevVer = d.string(forKey: "lastLaunchedAppVersion")
        let hadPriorInstall = prevVer != nil || !gistId.isEmpty || d.object(forKey: "menuBarStyle") != nil
        if hadPriorInstall && prevVer != curVer {
            upgradedToastVersion = curVer
            DispatchQueue.main.asyncAfter(deadline: .now() + 18.0) { [weak self] in
                if self?.upgradedToastVersion == curVer {
                    self?.upgradedToastVersion = nil
                }
            }
        }
        d.set(curVer, forKey: "lastLaunchedAppVersion")
    }

    func dismissUpgradedToast() {
        upgradedToastVersion = nil
    }

    private func configureGlobalHotkeyIfLive() {
        guard liveMode else { return }
        GlobalHotkeyManager.shared.configure(enabled: globalHotkeyEnabled) { [weak self] in
            self?.toggleDashboardFromHotkey()
        }
    }

    private func registerWindowLifecycleObservers() {
        winOpenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let win = note.object as? NSWindow else { return }
            let id = win.identifier?.rawValue ?? ""
            if id.hasPrefix("dashboard") || id.hasPrefix("settings") {
                Task { @MainActor in self?.applyActivationPolicy() }
            }
        }
        winCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let win = note.object as? NSWindow else { return }
            let id = win.identifier?.rawValue ?? ""
            if id.hasPrefix("dashboard") || id.hasPrefix("settings") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    Task { @MainActor in self?.applyActivationPolicy() }
                }
            }
        }
    }

    private func registerSleepWakeObservers() {
        let wsNC = NSWorkspace.shared.notificationCenter
        sleepObserver = wsNC.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSystemSleeping = true
                self.timer?.invalidate()
                self.codexTimer?.invalidate()
                self.releaseTimer?.invalidate()
                self.gistTimer?.invalidate()
                self.agyCliTimer?.invalidate()
            }
        }
        wakeObserver = wsNC.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSystemSleeping = false
                self.restartTimer()
                self.startCodexTimer()
                self.scheduleReleaseCheck()
                self.startGistTimer()
                self.startAgyCliQuotaTimer()
                self.refresh(force: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                    self?.refreshAgyCloudQuotaInBackground()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
                    self?.triggerAutoGistSyncIfNeeded(force: false)
                }
            }
        }
    }

    private func registerAppActivationObserver() {
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.checkClipboardAfterBrowserAuth()
            }
        }
    }

    // MARK: Refresh & Aggregation

    private struct Filters: Equatable {
        let days: DaysWindow
        let provider: ProviderFilter
        let device: String
        let project: String?
        let branch: String?
        let day: Date?
        let hour: Int?
        let model: String?
        let hideAutomated: Bool
        let query: String

        func aggregate(_ merged: ScanResult, using engine: UsageCollectorEngine,
                       overview: DashboardSnapshot?) -> DashboardSnapshot {
            if let overview, days == .d30, provider == .all, device == "all", project == nil,
               branch == nil, day == nil, hour == nil, model == nil, !hideAutomated, query.isEmpty {
                return overview
            }
            return engine.aggregate(merged, daysWindow: days, providerFilter: provider, deviceFilter: device,
                                    projectFilter: project, branchFilter: branch, dayFilter: day, hourFilter: hour,
                                    modelFilter: model, hideAutomatedSessions: hideAutomated, search: query)
        }
    }

    private var filters: Filters {
        Filters(days: daysWindow, provider: providerFilter, device: deviceFilter, project: projectFilter,
                branch: branchFilter, day: dayFilter, hour: hourFilter, model: modelFilter,
                hideAutomated: hideAutomatedSessions,
                query: search.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func refreshAndSync() {
        refresh()
        requestCodexQuota(.manual)
        if gistSyncEnabled { syncGistNow(silent: true) }
    }

    func showQuota(_ pool: QuotaPool, window: RateLimitWindowInfo, openWindow: Bool = false) {
        guard monitoredPools.contains(pool) else { return }
        let cycle = QuotaHistory.current(in: quotaCycles, pool: pool, window: window)
        historyPool = pool
        if let period = QuotaPeriod(rawValue: window.windowMinutes) { historyPeriod = period }
        selectedCycleID = cycle?.id
        viewMode = .pro
        page = .quotaHistory
        if openWindow { openDashboard() }
    }

    func refresh(force: Bool = false) {
        guard !isRefreshing, !isSystemSleeping || force else { return }
        isRefreshing = true
        let preferenceRevision = quotaPreferenceRevision
        let eng = engine
        worker.async { [weak self] in
            let raw = eng.scan(forceReloadAll: force)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRefreshing = false
                guard preferenceRevision == self.quotaPreferenceRevision, !self.pendingQuotaScan else {
                    self.pendingQuotaScan = false
                    self.refresh(force: force)
                    return
                }
                let prevRevision = self.rawLocalScan?.dataRevision
                self.rawLocalScan = raw
                let sameDay = self.overview.map { Formatters.calendarUTC8.isDate($0.generatedAt, inSameDayAs: Date()) } ?? false
                if !force, prevRevision != nil, prevRevision == raw.dataRevision, sameDay, self.overview != nil {
                    self.runPendingSync()
                    return
                }
                self.rebuildMergedScanAndAggregate()
                self.runPendingSync()
            }
        }
    }

    /// Synchronous load used by the snapshot renderer.
    func loadSynchronously(simulatedPeers: [DeviceSyncSnapshot]? = nil) {
        let raw = engine.scan()
        rawLocalScan = raw
        let peers = simulatedPeers ?? (gistSyncEnabled ? cachedPeers : [])
        syncedPeerCount = peers.count
        let merged = engine.mergeWithPeers(localScan: raw, localDeviceId: localDeviceId,
                                           localDeviceName: localDeviceName, peers: peers, deviceAliases: deviceAliases)
        lastMergedScan = merged
        let ov = engine.aggregate(merged, daysWindow: .d30, providerFilter: .all, search: "")
        overview = ov
        (quotaCycles, quotaTraces) = QuotaTrace.analyze(local: raw, merged: merged, overview: ov)
        if !historyPeriods.contains(historyPeriod) { historyPeriod = .weekly }
        todayCodexSpeed = QuotaHistory.todaySpeed(local: raw, cycles: quotaCycles)
        updateProgressSignals()
        reaggregateSynchronously()
    }

    private func rebuildMergedScanAndAggregate() {
        guard let raw = rawLocalScan else { return }
        let peers = gistSyncEnabled ? cachedPeers : []
        syncedPeerCount = peers.count
        if !gistSyncEnabled && deviceFilter != "all" { deviceFilter = "all" }
        mergeRevision += 1
        let revision = mergeRevision
        let current = filters, aliases = deviceAliases
        let eng = engine, locId = localDeviceId, locName = localDeviceName
        worker.async { [weak self] in
            let merged = eng.mergeWithPeers(localScan: raw, localDeviceId: locId, localDeviceName: locName,
                                             peers: peers, deviceAliases: aliases)
            let ov = eng.aggregate(merged, daysWindow: .d30, providerFilter: .all, search: "")
            let snap = current.aggregate(merged, using: eng, overview: ov)
            let (history, traces) = QuotaTrace.analyze(local: raw, merged: merged, overview: ov)
            let todaySpeed = QuotaHistory.todaySpeed(local: raw, cycles: history)
            DispatchQueue.main.async {
                guard let self, self.mergeRevision == revision else { return }
                self.filterRevision += 1
                self.lastMergedScan = merged
                self.overview = ov
                self.quotaCycles = history
                if !self.historyPeriods.contains(self.historyPeriod) { self.historyPeriod = .weekly }
                self.quotaTraces = traces
                self.todayCodexSpeed = todaySpeed
                if current == self.filters {
                    self.snapshot = snap
                } else {
                    self.reaggregate()
                }
                self.evaluateQuotaNotifications()
                self.evaluatePaceNotifications()
                self.updateProgressSignals()
            }
        }
    }

    func reaggregateSynchronously() {
        guard let merged = lastMergedScan else { return }
        snapshot = filters.aggregate(merged, using: engine, overview: overview)
    }

    private func reaggregate() {
        guard liveMode, let merged = lastMergedScan else { return }
        filterRevision += 1
        let revision = filterRevision
        // A drill-down often updates several filters in one UI action.
        DispatchQueue.main.async { [weak self] in
            guard let self, revision == self.filterRevision else { return }
            let current = self.filters, eng = self.engine, ov = self.overview
            self.worker.async { [weak self] in
                let snap = current.aggregate(merged, using: eng, overview: ov)
                DispatchQueue.main.async {
                    guard let self, revision == self.filterRevision, current == self.filters else { return }
                    self.snapshot = snap
                }
            }
        }
    }

    func exportQuotaHistory() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "quota-history-\(historyPool.rawValue)-\(historyPeriod.rawValue)m.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try QuotaHistory.export(visibleCycles).write(to: url, options: .atomic)
        } catch {
            NSApp.presentError(error)
        }
    }

    // MARK: Drill-Down & Session Context Inspector Helpers

    func toggleViewMode() {
        viewMode = (viewMode == .simple) ? .pro : .simple
    }

    func openSessionInProInspector(_ session: SessionRow) {
        clearSessionDrillFilters()
        providerFilter = .all
        deviceFilter = "all"
        search = ""
        if daysWindow == .d1 && !Formatters.calendarUTC8.isDateInToday(session.updatedAt) {
            daysWindow = .d30
        }
        viewMode = .pro
        page = .sessions
        selectedSessionId = session.id
        openDashboard()
    }

    func openProjectInPro(_ projectName: String) {
        providerFilter = .all
        deviceFilter = "all"
        search = ""
        if daysWindow == .d1 { daysWindow = .d30 }
        viewMode = .pro
        drillDownToProject(projectName)
        openDashboard()
    }

    func openQuotaHistoryInPro() {
        viewMode = .pro
        page = .quotaHistory
        openDashboard()
    }

    func openDashboardAndDrillToProject(_ projectName: String, todayOnly: Bool) {
        viewMode = .pro
        if todayOnly {
            dayFilter = Formatters.calendarUTC8.startOfDay(for: Date())
        } else {
            dayFilter = nil
        }
        projectFilter = projectName
        selectedSessionId = nil
        page = .sessions
        openDashboard()
    }

    func openDashboardAndDrillToDay(_ date: Date) {
        viewMode = .pro
        drillDownToDay(date)
        openDashboard()
    }

    func openDashboardAndDrillToHour(_ hour: Int) {
        viewMode = .pro
        drillDownToTodayHour(hour)
        openDashboard()
    }

    func drillDownToProject(_ projectName: String) {
        projectFilter = projectName
        branchFilter = nil
        dayFilter = nil
        hourFilter = nil
        modelFilter = nil
        selectedSessionId = nil
        page = .sessions
    }

    func drillDownToBranch(_ branchName: String) {
        branchFilter = branchName
        selectedSessionId = nil
        page = .sessions
    }

    func drillDownToDay(_ date: Date) {
        dayFilter = Formatters.calendarUTC8.startOfDay(for: date)
        hourFilter = nil
        projectFilter = nil
        branchFilter = nil
        modelFilter = nil
        clearAllChartSelections()
        selectedSessionId = nil
        page = .sessions
    }

    func drillDownToTodayHour(_ hour: Int) {
        dayFilter = Formatters.calendarUTC8.startOfDay(for: Date())
        hourFilter = hour
        clearAllChartSelections()
        selectedSessionId = nil
        page = .sessions
    }

    // MARK: Resilient Chart Hover, Sticky Non-Empty Latch & Click-to-Pin

    func clearAllChartSelections() {
        chartHoverSettleTask?.cancel()
        chartHoverSettleTask = nil
        lastChartHoverPoint = nil
        pinnedDay = nil
        hoveredDay = nil
        latchedDay = nil
        pinnedHour = nil
        hoveredHour = nil
        latchedHour = nil
        isHoveringChartTooltip = false

        popoverHoverSettleTask?.cancel()
        popoverHoverSettleTask = nil
        lastPopoverHoverPoint = nil
        popoverPinnedDay = nil
        popoverHoveredDay = nil
        popoverLatchedDay = nil
        popoverPinnedHour = nil
        popoverHoveredHour = nil
        popoverLatchedHour = nil
    }

    func clearUnpinnedChartHover() {
        chartHoverSettleTask?.cancel()
        chartHoverSettleTask = nil
        lastChartHoverPoint = nil
        hoveredDay = nil
        latchedDay = nil
        hoveredHour = nil
        latchedHour = nil
        isHoveringChartTooltip = false
    }

    func onChartPlotHoverEnded() {
        chartHoverSettleTask?.cancel()
        chartHoverSettleTask = nil
        lastChartHoverPoint = nil
        hoveredDay = nil
        hoveredHour = nil
    }

    func updateChartHoverHour(_ h: Int?, location: CGPoint) {
        guard !isHoveringChartTooltip else { return }
        let prev = lastChartHoverPoint
        lastChartHoverPoint = location
        if hoveredHour != h { hoveredHour = h }

        guard let h, let bins = snapshot?.hourly, (0..<bins.count).contains(h), bins[h].bucket.calls > 0 else {
            chartHoverSettleTask?.cancel()
            chartHoverSettleTask = nil
            return
        }
        if latchedHour == nil || latchedHour == h {
            chartHoverSettleTask?.cancel()
            chartHoverSettleTask = nil
            if latchedHour != h { latchedHour = h }
            return
        }
        let dy = prev.map { location.y - $0.y } ?? 0
        chartHoverSettleTask?.cancel()
        if dy < -1.5 {
            chartHoverSettleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 95_000_000)
                guard !Task.isCancelled, let self, !self.isHoveringChartTooltip else { return }
                if self.hoveredHour == h {
                    self.latchedHour = h
                }
            }
        } else {
            latchedHour = h
        }
    }

    func updateChartHoverDay(_ d: Date?, location: CGPoint) {
        guard !isHoveringChartTooltip else { return }
        let prev = lastChartHoverPoint
        lastChartHoverPoint = location
        if hoveredDay != d { hoveredDay = d }

        guard let d,
              let pt = snapshot?.dailySeries.first(where: { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: d) }),
              pt.bucket.calls > 0 else {
            chartHoverSettleTask?.cancel()
            chartHoverSettleTask = nil
            return
        }
        let alreadySame = latchedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: pt.date) } ?? false
        if latchedDay == nil || alreadySame {
            chartHoverSettleTask?.cancel()
            chartHoverSettleTask = nil
            if !alreadySame { latchedDay = pt.date }
            return
        }
        let dy = prev.map { location.y - $0.y } ?? 0
        chartHoverSettleTask?.cancel()
        if dy < -1.5 {
            let targetDate = pt.date
            chartHoverSettleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 95_000_000)
                guard !Task.isCancelled, let self, !self.isHoveringChartTooltip else { return }
                if let cur = self.hoveredDay, Formatters.calendarUTC8.isDate(cur, inSameDayAs: targetDate) {
                    self.latchedDay = targetDate
                }
            }
        } else {
            latchedDay = pt.date
        }
    }

    func clearUnpinnedPopoverHover() {
        popoverHoverSettleTask?.cancel()
        popoverHoverSettleTask = nil
        lastPopoverHoverPoint = nil
        popoverHoveredDay = nil
        popoverLatchedDay = nil
        popoverHoveredHour = nil
        popoverLatchedHour = nil
    }

    func onPopoverPlotHoverEnded() {
        popoverHoverSettleTask?.cancel()
        popoverHoverSettleTask = nil
        lastPopoverHoverPoint = nil
        popoverHoveredDay = nil
        popoverHoveredHour = nil
    }

    func updatePopoverHoverHour(_ h: Int?, location: CGPoint, bins: [HourBin]) {
        let prev = lastPopoverHoverPoint
        lastPopoverHoverPoint = location
        if popoverHoveredHour != h { popoverHoveredHour = h }

        guard let h, (0..<bins.count).contains(h), bins[h].bucket.calls > 0 else {
            popoverHoverSettleTask?.cancel()
            popoverHoverSettleTask = nil
            return
        }
        if popoverLatchedHour == nil || popoverLatchedHour == h {
            popoverHoverSettleTask?.cancel()
            popoverHoverSettleTask = nil
            if popoverLatchedHour != h { popoverLatchedHour = h }
            return
        }
        let dy = prev.map { location.y - $0.y } ?? 0
        popoverHoverSettleTask?.cancel()
        if dy < -1.5 {
            popoverHoverSettleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 95_000_000)
                guard !Task.isCancelled, let self else { return }
                if self.popoverHoveredHour == h {
                    self.popoverLatchedHour = h
                }
            }
        } else {
            popoverLatchedHour = h
        }
    }

    func updatePopoverHoverDay(_ d: Date?, location: CGPoint, days: [DailyPoint]) {
        let prev = lastPopoverHoverPoint
        lastPopoverHoverPoint = location
        if popoverHoveredDay != d { popoverHoveredDay = d }

        guard let d,
              let pt = days.first(where: { Formatters.calendarUTC8.isDate($0.date, inSameDayAs: d) }),
              pt.bucket.calls > 0 else {
            popoverHoverSettleTask?.cancel()
            popoverHoverSettleTask = nil
            return
        }
        let alreadySame = popoverLatchedDay.map { Formatters.calendarUTC8.isDate($0, inSameDayAs: pt.date) } ?? false
        if popoverLatchedDay == nil || alreadySame {
            popoverHoverSettleTask?.cancel()
            popoverHoverSettleTask = nil
            if !alreadySame { popoverLatchedDay = pt.date }
            return
        }
        let dy = prev.map { location.y - $0.y } ?? 0
        popoverHoverSettleTask?.cancel()
        if dy < -1.5 {
            let targetDate = pt.date
            popoverHoverSettleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 95_000_000)
                guard !Task.isCancelled, let self else { return }
                if let cur = self.popoverHoveredDay, Formatters.calendarUTC8.isDate(cur, inSameDayAs: targetDate) {
                    self.popoverLatchedDay = targetDate
                }
            }
        } else {
            popoverLatchedDay = pt.date
        }
    }

    func drillDownToModel(_ modelName: String) {
        modelFilter = modelName
        selectedSessionId = nil
        page = .sessions
    }

    func clearSessionDrillFilters() {
        projectFilter = nil
        branchFilter = nil
        dayFilter = nil
        hourFilter = nil
        modelFilter = nil
    }

    var inspectedSession: SessionRow? {
        guard let sid = selectedSessionId else { return nil }
        return snapshot?.sessions.first(where: { $0.id == sid })
    }

    var inspectedSessionSteps: [SessionStepPoint] {
        guard let sel = inspectedSession, let merged = lastMergedScan else { return [] }
        return engine.stepSeries(for: sel.sessionId, provider: sel.provider, in: merged)
    }

    var inspectedSessionSpeed: SpeedTotals? {
        guard let sel = inspectedSession, sel.provider == "codex", sel.isLocalDevice,
              let merged = lastMergedScan else { return nil }
        let plan = overview?.rateLimit?.planType ?? "unknown"
        return engine.sessionSpeedTotals(for: sel.sessionId, in: merged, plan: plan)
    }

    func copyRemoteSyncSetupCommand() {
        let gid = GistSyncService.normalizeGistId(gistId)
        guard !gid.isEmpty, gid.allSatisfy({ $0.isHexDigit }) else {
            gistStatusIsError = true
            gistStatusText = "请先连接有效的同步账本。"
            return
        }
        let cmd = "python3 scripts/sync_agent.py --gist-id \(gid)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        gistStatusIsError = false
        gistStatusText = "已复制单次同步命令。在远端仓库根目录运行，首次按提示输入 Token。"
    }

    private func localSnapshotForSync() async -> DeviceSyncSnapshot {
        let raw = rawLocalScan, eng = engine, id = localDeviceId, name = localDeviceName
        var result: DeviceSyncSnapshot = await withCheckedContinuation { continuation in
            worker.async {
                let snapshot = GistSyncService.buildLocalSnapshot(from: raw ?? eng.scan(), deviceId: id, deviceName: name)
                continuation.resume(returning: snapshot)
            }
        }
        if !monitorPartnerQuota { result.agyPartnerRateLimit = nil }
        return result
    }

    private func scheduleSearch() {
        searchWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.reaggregate() }
        }
        searchWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: w)
    }

    private func restartTimer() {
        timer?.invalidate()
        guard refreshIntervalSeconds > 0 else { return }
        let interval = TimeInterval(refreshIntervalSeconds)
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        t.tolerance = min(15.0, max(2.0, interval * 0.15))
        timer = t
    }

    private func startCodexTimer() {
        codexTimer?.invalidate()
        guard liveMode, codexPollingEnabled, !isSystemSleeping else { return }
        requestCodexQuota(.scheduled)
        let t = Timer.scheduledTimer(withTimeInterval: CodexQuotaPolling.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.requestCodexQuota(.scheduled) }
        }
        t.tolerance = 30.0
        codexTimer = t
    }

    func requestCodexQuota(_ trigger: CodexQuotaPolling.Trigger) {
        guard liveMode, codexPollingEnabled, !isSystemSleeping,
              codexPolling.begin(trigger, current: overview?.rateLimit) else { return }
        readingCodexQuota = true
        Task {
            defer {
                codexPolling.finish()
                readingCodexQuota = false
            }
            do {
                let value = try await Task.detached(priority: .utility) {
                    try CodexQuotaClient.read()
                }.value
                guard codexPollingEnabled else { return }
                try CodexQuotaCache().save(value)
                codexQueryStatus = "上次成功 " + Formatters.dateTimeShort.string(from: value.observedAt)
                if isRefreshing { pendingQuotaScan = true }
                else { refresh() }
            } catch {
                codexQueryStatus = ((error as? CodexQuotaClient.Failure) ?? .unavailable).message
            }
        }
    }

    private func startGistTimer() {
        gistTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.triggerAutoGistSyncIfNeeded(force: false) }
        }
        t.tolerance = 60.0
        gistTimer = t
    }

    private func startAgyCliQuotaTimer() {
        agyCliTimer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            self?.refreshAgyCloudQuotaInBackground()
        }
        let t = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshAgyCloudQuotaInBackground() }
        }
        t.tolerance = 25.0
        agyCliTimer = t
    }

    private func refreshAgyCloudQuotaInBackground() {
        guard !isSystemSleeping, !isRefreshingAgyCli else { return }
        // Skip spawning an external CLI subprocess when the local daemon already returned live quotas recently.
        if let lastDaemon = engine.lastLiveAgyDaemonSuccessAt, Date().timeIntervalSince(lastDaemon) < 170 {
            return
        }
        isRefreshingAgyCli = true
        let eng = engine
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let updated = eng.refreshAgyQuotasViaCLIIfAvailable()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRefreshingAgyCli = false
                if updated {
                    self.refresh(force: false)
                }
            }
        }
    }

    // MARK: One-Click GitHub Auth & Auto-Discovery Actions

    /// Opens GitHub's pre-filled token page (`scopes=gist`) and watches clipboard on return so user never has to paste or configure Gist ID.
    func startOneClickGitHubSetup() {
        baselinePasteboardCount = NSPasteboard.general.changeCount
        awaitingBrowserToken = true
        awaitingSince = Date()
        gistStatusIsError = false
        gistStatusText = "已在浏览器打开 GitHub：点网页底部绿色 Generate token 并复制，切回本窗口即自动完成绑定"
        NSWorkspace.shared.open(GistSyncService.tokenCreationURL)
    }

    func cancelAwaitingBrowserToken() {
        awaitingBrowserToken = false
        awaitingSince = nil
        gistStatusText = ""
        gistStatusIsError = false
    }

    private func checkClipboardAfterBrowserAuth() {
        guard awaitingBrowserToken, !isSyncingGist else { return }
        // Expire waiting mode after 10 minutes
        if let since = awaitingSince, Date().timeIntervalSince(since) > 600 {
            awaitingBrowserToken = false
            return
        }
        let pb = NSPasteboard.general
        guard pb.changeCount != baselinePasteboardCount,
              let copied = pb.string(forType: .string),
              let detected = GistSyncService.extractPrefixedGitHubToken(copied) else {
            return
        }
        baselinePasteboardCount = pb.changeCount
        connectWithToken(detected)
    }

    func pasteTokenFromClipboardAndConnect() {
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        let trimmed = copied.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            gistStatusIsError = true
            gistStatusText = "剪贴板为空，请先复制 GitHub Token"
            return
        }
        connectWithToken(trimmed)
    }

    func connectWithToken(_ rawToken: String) {
        guard !isSyncingGist else { return }
        let tok = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tok.isEmpty else {
            gistStatusIsError = true
            gistStatusText = GistSyncError.missingToken.localizedDescription
            return
        }

        isSyncingGist = true
        gistStatusIsError = false
        gistStatusText = "正在验证 GitHub 账号并自动匹配同步账本…"

        let preferredGid = gistId

        Task {
            defer { finishGistSync() }
            do {
                let localSnap = await localSnapshotForSync()
                let revision = quotaPreferenceRevision
                let result = try await GistSyncService.connectAndAutoSetup(
                    token: tok,
                    preferredGistId: preferredGid,
                    localSnapshot: localSnap
                )
                self.githubToken = tok
                self.githubUsername = result.username
                self.gistId = result.gistId
                self.applyPartnerChange(result.partnerChange, revision: revision)
                self.cachedPeers = result.peers
                self.syncedPeerCount = result.peers.count
                self.gistSyncEnabled = true
                self.awaitingBrowserToken = false
                self.manualTokenDraft = ""
                let now = Date()
                self.lastGistSyncDate = now
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "lastGistSyncEpoch")
                self.gistStatusIsError = false
                if result.createdNew {
                    self.gistStatusText = "已连接 @\(result.username) · 已自动创建私密同步账本（其他机器登录同账号即自动配对）"
                } else if result.peers.isEmpty {
                    self.gistStatusText = "已连接 @\(result.username) · 已关联已有同步账本"
                } else {
                    self.gistStatusText = "已连接 @\(result.username) · 已自动配对并汇总另外 \(result.peers.count) 台设备"
                }
            } catch {
                self.gistStatusIsError = true
                self.gistStatusText = error.localizedDescription
            }
        }
    }

    func migrateLegacyKeychainToken() {
        if let migrated = LocalTokenStore.migrateAndDeleteLegacyKeychainItem() {
            connectWithToken(migrated)
        } else {
            gistStatusIsError = true
            gistStatusText = "未能从旧钥匙串读取 Token，请直接粘贴或点击「去 GitHub 一键生成…」"
        }
    }

    func disconnectGitHub() {
        githubToken = ""
        githubUsername = ""
        gistSyncEnabled = false
        awaitingBrowserToken = false
        manualTokenDraft = ""
        gistStatusIsError = false
        gistStatusText = "已断开 GitHub 连接"
    }

    private func triggerAutoGistSyncIfNeeded(force: Bool) {
        guard gistSyncEnabled, !gistId.isEmpty, !githubToken.isEmpty else { return }
        if !force, let last = lastGistSyncDate, Date().timeIntervalSince(last) < 540 { return }
        syncGistNow(silent: !force)
    }

    func createSecretGist() {
        guard !isSyncingGist else { return }
        let tok = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tok.isEmpty else {
            gistStatusIsError = true
            gistStatusText = GistSyncError.missingToken.localizedDescription
            return
        }
        isSyncingGist = true
        gistStatusIsError = false
        gistStatusText = "正在创建私密 Gist 并上传本机快照…"

        Task {
            defer { finishGistSync() }
            do {
                let localSnap = await localSnapshotForSync()
                let revision = quotaPreferenceRevision
                let change = PartnerQuotaPreference.change(for: gistId)
                let newId = try await GistSyncService.createSecretGist(token: tok, localSnapshot: localSnap,
                                                                      partnerChange: change)
                self.gistId = newId
                self.applyPartnerChange(change, revision: revision)
                self.gistSyncEnabled = true
                let now = Date()
                self.lastGistSyncDate = now
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "lastGistSyncEpoch")
                self.gistStatusIsError = false
                self.gistStatusText = "已创建私密 Gist（复制 Gist ID 到其他机器即可汇总）"
            } catch {
                self.gistStatusIsError = true
                self.gistStatusText = error.localizedDescription
            }
        }
    }

    private func runPendingSync() {
        guard pendingSync, !isRefreshing, !isSyncingGist else { return }
        pendingSync = false
        if gistSyncEnabled && isGitHubConnected { syncGistNow(silent: true) }
    }

    private func finishGistSync() {
        isSyncingGist = false
        resumeLocalMonitoringIfNeeded()
        runPendingSync()
    }

    private func resumeLocalMonitoringIfNeeded() {
        // An empty ledger or a failed initial sync should leave local monitoring usable.
        if engine.monitorPartnerQuota != monitorPartnerQuota {
            engine.monitorPartnerQuota = monitorPartnerQuota
            quotaPreferenceRevision &+= 1
            refresh()
        }
    }

    func syncGistNow(silent: Bool = false) {
        guard !isSyncingGist else { return }
        if isRefreshing && gistSyncEnabled {
            pendingSync = true
            return
        }
        let tok = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let gid = GistSyncService.normalizeGistId(gistId)
        guard !tok.isEmpty else {
            if !silent {
                gistStatusIsError = true
                gistStatusText = GistSyncError.missingToken.localizedDescription
            }
            return
        }
        guard !gid.isEmpty else {
            if !silent {
                gistStatusIsError = true
                gistStatusText = GistSyncError.missingGistId.localizedDescription
            }
            return
        }

        isSyncingGist = true
        if !silent {
            gistStatusIsError = false
            gistStatusText = "正在与 GitHub Gist 同步…"
        }

        let syncWasEnabled = gistSyncEnabled
        Task {
            defer { finishGistSync() }
            do {
                let localSnap = await localSnapshotForSync()
                let revision = quotaPreferenceRevision
                let res = try await GistSyncService.syncWithGist(token: tok, gistId: gid,
                    localSnapshot: localSnap, partnerChange: PartnerQuotaPreference.change(for: gid))
                guard self.gistId == gid, self.githubToken == tok, !syncWasEnabled || self.gistSyncEnabled else { return }
                self.applyPartnerChange(res.partnerChange, revision: revision)
                let peers = res.peers
                self.cachedPeers = peers
                self.syncedPeerCount = peers.count
                if let cloudDir = res.directory {
                    var mergedAliases = cloudDir.aliases
                    for (k, v) in self.deviceAliases where mergedAliases[k] == nil {
                        mergedAliases[k] = v
                    }
                    if mergedAliases != self.deviceAliases {
                        self.deviceAliases = mergedAliases
                        UserDefaults.standard.set(mergedAliases, forKey: "deviceAliasesDict")
                    }
                }
                let now = Date()
                self.lastGistSyncDate = now
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "lastGistSyncEpoch")
                self.gistStatusIsError = false
                self.gistStatusText = peers.isEmpty
                    ? "本机快照已同步（暂未发现其他设备文件）"
                    : "同步完成 · 已汇总本机与另外 \(peers.count) 台设备"
                self.rebuildMergedScanAndAggregate()
            } catch {
                self.gistStatusIsError = true
                self.gistStatusText = error.localizedDescription
            }
        }
    }

    // MARK: Public Release checks

    private func scheduleReleaseCheck() {
        releaseTimer?.invalidate()
        guard liveMode, !isSystemSleeping, Bundle.main.bundleURL.pathExtension == "app" else { return }
        // On wake, avoid checking again after a very short sleep.
        if lastUpdateCheck.map({ Date().timeIntervalSince($0) >= 300 }) ?? true { checkForUpdatesNow() }
        let t = Timer.scheduledTimer(withTimeInterval: AppUpdater.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkForUpdatesNow() }
        }
        t.tolerance = 180.0
        releaseTimer = t
    }

    func checkForUpdatesNow() {
        guard !isCheckingUpdate, !isUpdatingApp, !isSystemSleeping else { return }
        isCheckingUpdate = true
        lastUpdateCheck = Date()
        updateStatusIsError = false
        updateStatusText = "正在检查 GitHub 正式版…"
        Task {
            defer { isCheckingUpdate = false }
            do {
                let ready = try await updater.prepare(alreadyReady: availableUpdate) { [weak self] message in
                    await self?.showUpdateStage(message)
                }
                availableUpdate = ready
                if let ready {
                    updateStatusText = "v\(ready.version) 已下载并通过校验"
                    notifyUpdateReady(ready)
                } else {
                    updateStatusText = "当前已是最新版本"
                }
            } catch {
                availableUpdate = nil
                updateStatusIsError = true
                updateStatusText = error.localizedDescription
            }
        }
    }

    private func showUpdateStage(_ message: String) {
        availableUpdate = nil
        updateStatusText = message
    }

    // A notification opens the dashboard. Only an explicit restart button may install.
    private func notifyUpdateReady(_ release: GitHubRelease) {
        let key = "lastReadyReleaseDigest"
        guard canUseUserNotifications, UserDefaults.standard.string(forKey: key) != release.sha256 else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional, availableUpdate == release else { return }
            let content = UNMutableNotificationContent()
            content.title = "Token 用量监控 v\(release.version) 已就绪"
            content.body = "安装包已通过校验，可在菜单栏或主窗口点击「重启安装」。"
            do {
                try await center.add(UNNotificationRequest(identifier: "public-release-ready", content: content, trigger: nil))
                UserDefaults.standard.set(release.sha256, forKey: key)
            } catch {
                // The in-app prompt is always available even without system notifications.
            }
        }
    }

    func installAvailableUpdate() {
        guard liveMode, !isCheckingUpdate, !isUpdatingApp, let release = availableUpdate else { return }
        isUpdatingApp = true
        updateStatusIsError = false
        updateStatusText = "正在复核版本和安装包…"
        Task {
            do {
                try await updater.install(release)
            } catch {
                isUpdatingApp = false
                if let issue = error as? AppUpdateError {
                    switch issue {
                    case .changedRelease, .checksumMismatch, .invalidRelease, .missingAsset, .unexpectedBundle, .signatureInvalid:
                        availableUpdate = nil
                    default: break
                    }
                }
                updateStatusIsError = true
                updateStatusText = error.localizedDescription
            }
        }
    }

    // MARK: Menu bar

    func menuBarTitle(_ statuses: [QuotaStatus]) -> String {
        guard let ov = overview else { return "" }
        let today = Formatters.compactTokens(ov.today.totalTokens)
        func peak(_ pool: QuotaPool) -> Int? {
            statuses.filter { $0.id.pool == pool && $0.reading.age == .fresh }
                .map { Int($0.reading.window.usedPercent.rounded()) }.max()
        }
        let oaPct = peak(.codex), gPct = peak(.gemini), pPct = peak(.partner)
        let oaStr = oaPct.map { "Codex 已用 \($0)%" } ?? statuses.first(where: { $0.id.pool == .codex })?.menuTitle
        let googleDetailStr: String? = {
            if let g = gPct, let p = pPct { return "Google 已用 \(g)%/\(p)%" }
            if let g = gPct { return "Google 已用 \(g)%" }
            if let p = pPct { return "Google 已用 \(p)%" }
            return nil
        }()
        let googlePeakStr: String? = {
            let vals = [gPct, pPct].compactMap { $0 }
            guard let m = vals.max() else { return nil }
            return "Google 已用 \(m)%"
        }()

        let detailParts = [oaStr, googleDetailStr].compactMap { $0 }
        let detailJoined = detailParts.isEmpty ? nil : detailParts.joined(separator: " · ")

        let peakParts = [oaStr, googlePeakStr].compactMap { $0 }
        let peakJoined = peakParts.isEmpty ? nil : peakParts.joined(separator: " · ")

        let fallback = statuses.first?.menuTitle ?? today
        switch menuBarStyle {
        case .compactGauge: return statuses.first?.menuTitle ?? today
        case .todayAndTripleQuota: return detailJoined.map { "\(today) · \($0)" } ?? today
        case .todayAndDualQuota: return peakJoined.map { "\(today) · \($0)" } ?? today
        case .todayAndQuota: return oaStr.map { "\(today) · \($0)" } ?? today
        case .tripleQuotaOnly: return detailJoined ?? fallback
        case .dualQuotaOnly: return peakJoined ?? fallback
        case .todayOnly: return today
        case .quotaOnly: return oaStr ?? "Codex 暂无读数"
        case .iconOnly: return ""
        }
    }

    // MARK: Native Quota Threshold & Full-Recovery Notifications

    private struct QuotaAlertRecord: Codable {
        var cycleTag: String
        var notifiedTier: Int // 0 = none, 1 = >=80%, 2 = >=95%
        var peakPercent: Double
    }

    private var canUseUserNotifications: Bool {
        liveMode && Bundle.main.bundleURL.pathExtension == "app"
    }

    private func requestNotificationPermissionIfNeeded() {
        guard canUseUserNotifications else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            Task { @MainActor in self?.checkNotificationStatus() }
        }
    }

    func checkNotificationStatus() {
        guard canUseUserNotifications else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let denied = settings.authorizationStatus == .denied
            Task { @MainActor in
                self?.notificationWarning = denied
                    ? "macOS 通知已关闭。仍会在应用内提示，可在系统设置的“通知”中允许横幅。" : nil
            }
        }
    }

    func openProgress(pool: QuotaPool, period: QuotaPeriod, reset: Date, openWindow: Bool) {
        guard monitoredPools.contains(pool) else { return }
        historyPool = pool
        historyPeriod = period
        selectedCycleID = visibleCycles.first { abs($0.reset.timeIntervalSince(reset)) <= 60 }?.id
            ?? "\(pool.rawValue)-\(period.rawValue)-\(reset.timeIntervalSince1970)"
        viewMode = .pro
        page = .quotaHistory
        progressJump &+= 1
        if openWindow { openDashboard() }
    }

    private func updateProgressSignals() {
        guard progressNotificationsEnabled, rawLocalScan?.statistics.unreadable == 0 else {
            progressSignals = []
            return
        }
        let now = Date()
        let current = quotaStatuses
        let alerts = ProgressSignal.active(in: quotaCycles, threshold: progressThreshold, now: now).filter { alert in
            return current.contains {
                $0.id == QuotaSlot(pool: alert.cycle.pool, period: alert.cycle.period) &&
                $0.reading.age == .fresh && abs($0.reading.reset?.timeIntervalSince(alert.cycle.reset) ?? .infinity) <= 60
            }
        }
        progressSignals = alerts
        guard canUseUserNotifications else { return }
        // A pre-1.10 notification used raw tokens. Retire only those obsolete
        // Codex notices, leaving all other alerts and valid cooldowns intact.
        let prefs = UserDefaults.standard
        if !prefs.bool(forKey: "speedNoticeMigration1"), !quotaCycles.isEmpty {
            for period in QuotaPeriod.allCases {
                let id = "codex-\(period.rawValue)"
                let key = "quotaProgressNoticeV1." + id
                if let reset = prefs.object(forKey: key) as? Double,
                   let cycle = quotaCycles.first(where: { $0.pool == .codex && $0.period == period &&
                       abs($0.reset.timeIntervalSince1970 - reset) <= 60 && $0.end > Date() }),
                   !alerts.contains(where: { $0.cycle.id == cycle.id }) {
                    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["\(key).\(Int(reset))"])
                    prefs.removeObject(forKey: key)
                }
            }
            prefs.set(true, forKey: "speedNoticeMigration1")
        }
        for alert in alerts {
            let key = "quotaProgressNoticeV1." + alert.id
            let reset = alert.cycle.reset.timeIntervalSince1970
            let previous = UserDefaults.standard.object(forKey: key) as? Double
            guard alert.shouldNotify(lastReset: previous) else { continue }
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.message
            content.sound = .default
            content.userInfo = ["progressPool": alert.cycle.pool.rawValue,
                                "progressPeriod": alert.cycle.period.rawValue, "progressReset": reset]
            sendOnce(key: key, reset: reset, content: content) { store in
                store.progressNotificationsEnabled && store.progressSignals.contains { $0.cycle.id == alert.cycle.id }
            }
        }
    }

    private func evaluatePaceNotifications() {
        guard canUseUserNotifications, paceNotificationsEnabled else { return }
        for status in quotaStatuses where status.fast {
            let key = status.id.noticeKey
            guard let date = status.reading.reset,
                  status.shouldNotify(lastReset: UserDefaults.standard.object(forKey: key) as? Double) else { continue }
            let content = UNMutableNotificationContent()
            content.title = "\(status.id.name) 消耗偏快"
            content.body = "\(status.reading.paceText ?? "")。按近期速度，\(status.outcome)。"
            content.userInfo = ["pacePool": status.id.pool.rawValue, "pacePeriod": status.id.period.rawValue]
            sendOnce(key: key, reset: date.timeIntervalSince1970, content: content) { store in
                store.paceNotificationsEnabled && store.quotaStatuses.contains {
                    $0.id == status.id && $0.fast && $0.reading.reset == date
                }
            }
        }
    }

    private func sendOnce(key: String, reset: Double, content: UNNotificationContent,
                          valid: @escaping (UsageStore) -> Bool) {
        guard nextNotificationAttempt[key] ?? .distantPast <= Date(),
              notifyingWindows.insert(key).inserted else { return }
        let request = UNNotificationRequest(identifier: "\(key).\(Int(reset))", content: content, trigger: nil)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.notifyingWindows.remove(key) }
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional, valid(self) else { return }
            do {
                try await center.add(request)
                UserDefaults.standard.set(reset, forKey: key)
                self.notificationWarning = nil
            } catch {
                self.nextNotificationAttempt[key] = Date().addingTimeInterval(600)
                self.notificationWarning = "未能发送系统通知，仍会在应用内提示。"
            }
        }
    }

    private func evaluateQuotaNotifications() {
        guard quotaNotificationsEnabled, canUseUserNotifications else { return }
        let d = UserDefaults.standard
        let storeKey = "quotaAlertRecordsV1"
        let isInitialSeed = (d.data(forKey: storeKey) == nil)
        var records: [String: QuotaAlertRecord] = [:]
        if let raw = d.data(forKey: storeKey),
           let decoded = try? JSONDecoder().decode([String: QuotaAlertRecord].self, from: raw) {
            records = decoded
        }

        var changed = isInitialSeed
        for status in quotaStatuses where status.reading.age == .fresh {
            let pool = status.id.pool
            let prefix = pool == .codex ? "openai" : (pool == .gemini ? "gemini" : "claude")
            let key = prefix + (status.id.period == .weekly ? "-week" : "-5h")
            let label = "\(pool.name) \(status.id.period.name)限额"
            let w = status.reading.window
            let pct = w.usedPercent
            let cycleTag: String = {
                if let r = w.resetsAt, r > Date() {
                    return String(Int((r.timeIntervalSince1970 / 600.0).rounded()))
                }
                return "idle"
            }()
            let tier: Int = pct >= 95.0 ? 2 : (pct >= 80.0 ? 1 : 0)

            if isInitialSeed || records[key] == nil {
                records[key] = QuotaAlertRecord(cycleTag: cycleTag, notifiedTier: tier, peakPercent: pct)
                changed = true
                continue
            }

            var prev = records[key]!
            let resetOccurred = (prev.cycleTag != cycleTag && prev.cycleTag != "idle") || (prev.peakPercent >= 75.0 && pct < 5.0)

            if resetOccurred {
                if prev.peakPercent >= 75.0 && pct < 10.0 {
                    postQuotaNotification(
                        id: "\(key)-recovered-\(Int(Date().timeIntervalSince1970))",
                        title: "额度已重置",
                        body: "\(label) 已重置，剩余 \(status.reading.label)。"
                    )
                }
                prev = QuotaAlertRecord(cycleTag: cycleTag, notifiedTier: tier, peakPercent: pct)
                records[key] = prev
                changed = true
                continue
            }

            if cycleTag != prev.cycleTag {
                prev.cycleTag = cycleTag
                changed = true
            }
            if pct > prev.peakPercent {
                prev.peakPercent = pct
                changed = true
            }
            if tier > prev.notifiedTier {
                let pctInt = Int(pct.rounded())
                let head = tier >= 2 ? "额度即将耗尽 (\(pctInt)%)" : "额度接近上限 (\(pctInt)%)"
                postQuotaNotification(
                    id: "\(key)-tier\(tier)-\(cycleTag)",
                    title: head,
                    body: "\(label) 已使用 \(pctInt)%（\(w.shortCountdownText())）。"
                )
                prev.notifiedTier = tier
                changed = true
            }
            records[key] = prev
        }

        if changed, let encoded = try? JSONEncoder().encode(records) {
            d.set(encoded, forKey: storeKey)
        }
    }

    private func postQuotaNotification(id: String, title: String, body: String) {
        guard canUseUserNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    // MARK: Peer Device Aliasing & Retired Device Cleanup

    func beginEditingPeerAlias(deviceId: String, currentName: String) {
        confirmingDeleteDeviceId = nil
        editingAliasDeviceId = deviceId
        aliasDraftText = currentName
    }

    func cancelEditingPeerAlias() {
        editingAliasDeviceId = nil
        aliasDraftText = ""
    }

    func savePeerAlias(deviceId: String, rawName: String) {
        let trimmed = aliasDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = deviceAliases
        if trimmed.isEmpty || trimmed == rawName {
            next.removeValue(forKey: deviceId)
        } else {
            next[deviceId] = trimmed
        }
        deviceAliases = next
        UserDefaults.standard.set(next, forKey: "deviceAliasesDict")
        editingAliasDeviceId = nil
        aliasDraftText = ""
        rebuildMergedScanAndAggregate()

        let tok = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let gid = GistSyncService.normalizeGistId(gistId)
        guard !tok.isEmpty, !gid.isEmpty else { return }
        let cfg = DeviceDirectoryConfig(schemaVersion: 1, aliases: next)
        Task {
            try? await GistSyncService.patchDeviceDirectory(token: tok, gistId: gid, config: cfg)
        }
    }

    func removePeerDevice(_ peerDeviceId: String) {
        confirmingDeleteDeviceId = nil
        cachedPeers.removeAll { $0.deviceId == peerDeviceId }
        syncedPeerCount = cachedPeers.count
        if deviceFilter == peerDeviceId {
            deviceFilter = "all"
        }
        GistSyncService.saveCachedPeers(cachedPeers, excludingDeviceId: localDeviceId)
        rebuildMergedScanAndAggregate()

        let tok = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let gid = GistSyncService.normalizeGistId(gistId)
        guard !tok.isEmpty, !gid.isEmpty else { return }
        gistStatusIsError = false
        gistStatusText = "正在从同步账本移除该旧设备记录…"
        Task {
            do {
                try await GistSyncService.deletePeerDeviceFromGist(token: tok, gistId: gid, peerDeviceId: peerDeviceId)
                self.gistStatusIsError = false
                self.gistStatusText = "已从多机账本移除该设备记录"
            } catch {
                self.gistStatusIsError = true
                self.gistStatusText = error.localizedDescription
            }
        }
    }

    // MARK: App-level actions

    private var hasVisiblePrimaryWindows: Bool {
        (NSApp?.windows ?? []).contains { w in
            guard w.isVisible else { return false }
            let id = w.identifier?.rawValue ?? ""
            return id.hasPrefix("dashboard") || id.hasPrefix("settings")
        }
    }

    func applyActivationPolicy() {
        switch dockMode {
        case .always:
            NSApp?.setActivationPolicy(.regular)
        case .menuBarOnly:
            NSApp?.setActivationPolicy(.accessory)
        case .smart:
            NSApp?.setActivationPolicy(hasVisiblePrimaryWindows ? .regular : .accessory)
        }
    }

    func dismissMenuBarPopover() {
        clearUnpinnedPopoverHover()
        dismissPopoverAction?()
        if let popWin = menuBarPopoverWindow, popWin.isVisible {
            popWin.close()
        }
    }

    func openDashboard() {
        if dockMode == .smart || dockMode == .always {
            NSApp?.setActivationPolicy(.regular)
        }
        openDashboardAction?()
        dismissMenuBarPopover()
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            if let popWin = self?.menuBarPopoverWindow, popWin.isVisible {
                popWin.close()
            }
            for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("dashboard") == true {
                w.makeKeyAndOrderFront(nil)
                w.orderFrontRegardless()
            }
        }
    }

    func openSettingsFrontmost() {
        if dockMode == .smart || dockMode == .always {
            NSApp?.setActivationPolicy(.regular)
        }
        openSettingsAction?()
        dismissMenuBarPopover()
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            if let popWin = self?.menuBarPopoverWindow, popWin.isVisible {
                popWin.close()
            }
            for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("settings") == true {
                w.makeKeyAndOrderFront(nil)
                w.orderFrontRegardless()
            }
        }
    }

    func toggleDashboardFromHotkey() {
        if let win = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("dashboard") == true }),
           win.isVisible && NSApp.isActive && win.isKeyWindow {
            win.close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.applyActivationPolicy()
            }
        } else {
            openDashboard()
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let fm = FileManager.default
        if enabled {
            let exec = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0]
            let plist: [String: Any] = [
                "Label": Self.launchAgentLabel,
                "ProgramArguments": [exec, "--background"],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            try? fm.createDirectory(at: Self.launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: Self.launchAgentURL)
            }
        } else {
            try? fm.removeItem(at: Self.launchAgentURL)
        }
        launchAtLogin = fm.fileExists(atPath: Self.launchAgentURL.path)
    }

    func openPricingFile() {
        let plugin = NSString(string: "~/.gemini/config/plugins/token-usage-monitor/pricing.json").expandingTildeInPath
        if FileManager.default.fileExists(atPath: plugin) {
            NSWorkspace.shared.open(URL(fileURLWithPath: plugin))
        } else if let b = Bundle.main.url(forResource: "pricing", withExtension: "json") {
            NSWorkspace.shared.open(b)
        }
    }

    func exportJSON() {
        exportData(.json)
    }

    func exportData(_ format: UsageExportFormat) {
        if page == .quotaHistory && format == .json {
            exportQuotaHistory()
            return
        }
        guard let snap = snapshot else { return }
        let panel = NSSavePanel()
        let todayStr = Formatters.dayFormatter.string(from: Date())
        panel.nameFieldStringValue = format.defaultFilename(dateString: todayStr)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try UsageExporter.encode(
                format: format,
                snapshot: snap,
                daysWindow: daysWindow,
                providerFilter: providerFilter,
                deviceFilter: deviceFilter
            )
            try data.write(to: url, options: .atomic)
        } catch {
            NSApp.presentError(error)
        }
    }

    func copyMarkdownSummary() {
        guard let snap = snapshot else { return }
        let md = UsageExporter.markdownReport(
            snapshot: snap,
            daysWindow: daysWindow,
            providerFilter: providerFilter
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
    }
}
