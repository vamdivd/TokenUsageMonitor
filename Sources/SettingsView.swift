import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    var previewConnected: Bool = false

    var body: some View {
        Form {
            Section("菜单栏与提醒") {
                Picker("显示内容", selection: $store.menuBarStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { Text($0.label).tag($0) }
                }
                Picker("Dock 与 ⌘Tab", selection: $store.dockMode) {
                    ForEach(DockVisibilityMode.allCases) { Text($0.label).tag($0) }
                }
                Toggle("全局快捷键 (⌥⌘T) 呼出/收起主面板", isOn: $store.globalHotkeyEnabled)
                    .toggleStyle(.switch)
                Toggle("额度预警与满血恢复通知", isOn: $store.quotaNotificationsEnabled)
                    .toggleStyle(.switch)
                Toggle("登录时自动启动", isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { store.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
            }

            if store.isGitHubConnected || previewConnected {
                connectedSyncSection
            } else {
                unconnectedSyncSection
            }

            Section("本地数据") {
                Picker("自动刷新", selection: $store.refreshIntervalSeconds) {
                    Text("每 15 秒").tag(15)
                    Text("每 30 秒").tag(30)
                    Text("每分钟").tag(60)
                    Text("每 5 分钟").tag(300)
                }
                LabeledContent("上次扫描") {
                    Text(store.lastScanSummary).font(.caption).foregroundStyle(.secondary)
                    Button("重新索引") { store.refresh(force: true) }
                        .disabled(store.isRefreshing)
                        .help("重新读取全部本机日志并重建解析缓存，保留原始日志和额度历史。")
                }
                LabeledContent("Codex") {
                    Text(UsageCollectorEngine.codexHome).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                LabeledContent("Antigravity") {
                    Text("~/.gemini/antigravity").foregroundStyle(.secondary)
                }
                LabeledContent("参考单价") {
                    Button("编辑 pricing.json…") { store.openPricingFile() }
                }
                LabeledContent("导出") {
                    Button("导出当前视图为 JSON…") { store.exportJSON() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: min((store.isGitHubConnected || previewConnected) ? 830 : 745,
                                       (NSScreen.main?.visibleFrame.height ?? 900) - 80))
    }

    // MARK: Unconnected One-Click Wizard

    private var unconnectedSyncSection: some View {
        Section {
            LabeledContent("本机名称") {
                TextField("", text: $store.localDeviceName, prompt: Text("例如：MacBook Pro"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }

            LabeledContent("连接账号") {
                if store.isSyncingGist {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在验证并自动配对账本…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                } else if store.awaitingBrowserToken {
                    HStack(spacing: 8) {
                        Button("粘贴并完成连接") {
                            store.pasteTokenFromClipboardAndConnect()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("取消") {
                            store.cancelAwaitingBrowserToken()
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        Button("去 GitHub 一键生成…") {
                            store.startOneClickGitHubSetup()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("粘贴已有 Token") {
                            store.pasteTokenFromClipboardAndConnect()
                        }

                        if !store.gistId.isEmpty {
                            Button("迁入旧钥匙串凭证") {
                                store.migrateLegacyKeychainToken()
                            }
                        }
                    }
                }
            }

            if !store.gistStatusText.isEmpty {
                Text(store.gistStatusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(store.gistStatusIsError ? Color(nsColor: .systemRed) : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("多机同步")
        } footer: {
            Text("使用方法：点「去 GitHub 一键生成」（网页已自动填好备注并勾好唯一的 gist 权限）→ 滚到网页底部点绿色 Generate token 并点复制 → 切回本窗口即自动完成绑定。其他机器用同一账号做相同操作会自动配对同一私密账本，无需填写 Gist ID。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Connected Clean Section

    private var connectedSyncSection: some View {
        Section {
            LabeledContent("GitHub 账号") {
                HStack(spacing: 8) {
                    Dot(color: Color(nsColor: .systemGreen), size: 7)
                    Text(store.githubUsername.isEmpty ? "已绑定本机同步凭证" : "@\(store.githubUsername)")
                        .font(.system(size: 12.5, weight: .medium))
                    Button("断开") {
                        store.disconnectGitHub()
                    }
                    .controlSize(.small)
                }
            }

            Toggle("自动同步多台设备", isOn: $store.gistSyncEnabled)
                .toggleStyle(.switch)

            LabeledContent("本机名称") {
                TextField("", text: $store.localDeviceName, prompt: Text("例如：MacBook Pro"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }

            LabeledContent("同步状态") {
                HStack(spacing: 10) {
                    Text(syncStatusSummary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(store.gistStatusIsError ? Color(nsColor: .systemRed) : .secondary)
                        .lineLimit(1)
                    Button(store.isSyncingGist ? "同步中…" : "立即同步") {
                        store.syncGistNow(silent: false)
                    }
                    .disabled(store.isSyncingGist)
                }
            }

            let peerDevices = (store.overview?.devices ?? []).filter { !$0.isLocal }
            if !peerDevices.isEmpty {
                LabeledContent("同伴设备") {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(peerDevices) { dev in
                            if store.editingAliasDeviceId == dev.deviceId {
                                HStack(spacing: 6) {
                                    TextField("", text: $store.aliasDraftText, prompt: Text(dev.effectiveRawName))
                                        .labelsHidden()
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 138)
                                    Button("保存") {
                                        store.savePeerAlias(deviceId: dev.deviceId, rawName: dev.effectiveRawName)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    Button("取消") {
                                        store.cancelEditingPeerAlias()
                                    }
                                    .controlSize(.small)
                                }
                            } else if store.confirmingDeleteDeviceId == dev.deviceId {
                                HStack(spacing: 6) {
                                    Text("确认移除 \(dev.deviceName)？")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color(nsColor: .systemOrange))
                                    Button("确认", role: .destructive) {
                                        store.removePeerDevice(dev.deviceId)
                                    }
                                    .controlSize(.small)
                                    Button("取消") {
                                        store.confirmingDeleteDeviceId = nil
                                    }
                                    .controlSize(.small)
                                }
                            } else {
                                HStack(spacing: 6) {
                                    Dot(
                                        color: dev.isStale()
                                            ? Color(nsColor: .systemOrange)
                                            : Color(nsColor: .systemGreen),
                                        size: 6
                                    )
                                    Text(dev.deviceName)
                                        .font(.system(size: 11.5, weight: .medium))
                                    if dev.deviceName != dev.effectiveRawName {
                                        Text("(\(dev.effectiveRawName))")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text("· \(dev.isStale() ? "超24h未上报" : Formatters.relative(dev.lastSyncedAt))")
                                        .font(.system(size: 11))
                                        .foregroundStyle(dev.isStale() ? Color(nsColor: .systemOrange) : .secondary)
                                    Button("备注") {
                                        store.beginEditingPeerAlias(deviceId: dev.deviceId, currentName: dev.deviceName)
                                    }
                                    .controlSize(.mini)
                                    Button("移除") {
                                        store.confirmingDeleteDeviceId = dev.deviceId
                                    }
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }
                }
            }

            LabeledContent("远端机器") {
                Button("复制远端单次同步命令") {
                    store.copyRemoteSyncSetupCommand()
                }
                .controlSize(.small)
            }

            LabeledContent("在线升级") {
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("当前 v\(AppUpdater.currentVersion)")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)

                        if let upd = store.availableUpdate {
                            Button {
                                store.checkForUpdatesNow()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .controlSize(.small)
                            .disabled(store.isCheckingUpdate || store.isUpdatingApp)
                            .help("重新拉取云端最新清单")

                            Button(store.isUpdatingApp ? "正在升级…" : "一键升级至 v\(upd.version) 并重启") {
                                store.installAvailableUpdate()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(store.isUpdatingApp)
                        } else {
                            let cloudAlreadyCurrent = store.latestReleaseManifest.map {
                                $0.version == AppUpdater.currentVersion && $0.build >= AppUpdater.currentBuild
                            } ?? false

                            Button(store.isCheckingUpdate ? "检查中…" : "检查更新") {
                                store.checkForUpdatesNow()
                            }
                            .controlSize(.small)
                            .disabled(store.isCheckingUpdate || store.isPublishingUpdate)

                            Button(store.isPublishingUpdate
                                   ? "推送中…"
                                   : (cloudAlreadyCurrent ? "云端已同步 (重新推送)" : "推送本机版本至其他设备")) {
                                store.publishCurrentAppToOtherDevices()
                            }
                            .controlSize(.small)
                            .disabled(store.isPublishingUpdate || store.isCheckingUpdate)
                        }
                    }

                    if !store.updateStatusText.isEmpty {
                        Text(store.updateStatusText)
                            .font(.system(size: 11))
                            .foregroundStyle(store.updateStatusIsError ? Color(nsColor: .systemRed) : .secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
        } header: {
            Text("多机同步")
        } footer: {
            Text("同步内容包括按小时统计的用量、额度读数、设备名、项目路径、分支和脱敏标题。标题可能来自首条消息，连接前请确认这些信息可共享。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private var syncStatusSummary: String {
        if !store.gistStatusText.isEmpty {
            return store.gistStatusText
        }
        if let d = store.lastGistSyncDate {
            let peerInfo = store.syncedPeerCount > 0 ? " · 共 \(store.syncedPeerCount + 1) 台设备" : ""
            return "上次同步 \(Formatters.relative(d))\(peerInfo)"
        }
        return store.gistSyncEnabled ? "待同步" : "已暂停"
    }
}
