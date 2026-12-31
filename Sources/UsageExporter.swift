import Foundation

enum UsageExportFormat: String, CaseIterable, Identifiable {
    case json = "json"
    case sessionsCSV = "sessions_csv"
    case projectsCSV = "projects_csv"
    case modelsCSV = "models_csv"
    case dailyCSV = "daily_csv"
    case markdown = "markdown"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .json: return "导出统计快照 JSON…"
        case .sessionsCSV: return "导出会话明细 CSV…"
        case .projectsCSV: return "导出项目汇总 CSV…"
        case .modelsCSV: return "导出模型汇总 CSV…"
        case .dailyCSV: return "导出每日/分时序列 CSV…"
        case .markdown: return "导出 Markdown 报表…"
        }
    }

    var fileExtension: String {
        switch self {
        case .json: return "json"
        case .markdown: return "md"
        case .sessionsCSV, .projectsCSV, .modelsCSV, .dailyCSV: return "csv"
        }
    }

    func defaultFilename(dateString: String) -> String {
        switch self {
        case .json: return "token-usage-\(dateString).json"
        case .sessionsCSV: return "token-sessions-\(dateString).csv"
        case .projectsCSV: return "token-projects-\(dateString).csv"
        case .modelsCSV: return "token-models-\(dateString).csv"
        case .dailyCSV: return "token-series-\(dateString).csv"
        case .markdown: return "token-report-\(dateString).md"
        }
    }
}

enum UsageExporter {
    private static let utf8BOM = Data([0xEF, 0xBB, 0xBF])

    /// Anonymize local home directory paths before writing any export file.
    private static func safePath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        let home = NSHomeDirectory()
        if s.hasPrefix(home) {
            s = "~" + String(s.dropFirst(home.count))
        } else if s.hasPrefix("/Users/") || s.hasPrefix("/home/") {
            let parts = s.split(separator: "/")
            if parts.count >= 2 {
                let tail = parts.dropFirst(2).joined(separator: "/")
                s = tail.isEmpty ? "~" : "~/\(tail)"
            }
        }
        return s
    }

    /// RFC 4180 CSV field escaping + spreadsheet formula injection guard on text fields.
    static func csvField(_ raw: String, guardFormula: Bool = false) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if guardFormula, let first = cleaned.first, ["=", "+", "@", "\t"].contains(first) {
            cleaned = "'" + cleaned
        } else if guardFormula, cleaned.hasPrefix("-"), Double(cleaned) == nil {
            cleaned = "'" + cleaned
        }
        if cleaned.contains(",") || cleaned.contains("\"") || cleaned.contains("\n") || cleaned.hasPrefix(" ") || cleaned.hasSuffix(" ") {
            let escaped = cleaned.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return cleaned
    }

    private static func encodeCSV(_ rows: [[String]]) -> Data {
        let text = rows.map { $0.joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        var out = utf8BOM
        out.append(Data(text.utf8))
        return out
    }

    private static func bucketJSON(_ x: UsageBucket) -> [String: Any] {
        [
            "calls": x.calls,
            "uncached_input": x.uncachedInput,
            "cache_read": x.cacheRead,
            "cache_write": x.cacheWrite,
            "output": x.output,
            "reasoning": x.reasoning,
            "total_tokens": x.totalTokens,
            "cache_hit_rate_pct": (x.cacheHitRate * 100).rounded() / 100,
            "est_cost_usd": (x.estCostUSD * 100).rounded() / 100,
            "cache_savings_usd": (x.cacheSavingsUSD * 100).rounded() / 100
        ]
    }

    static func encode(
        format: UsageExportFormat,
        snapshot snap: DashboardSnapshot,
        daysWindow: DaysWindow,
        providerFilter: ProviderFilter,
        deviceFilter: String
    ) throws -> Data {
        switch format {
        case .json:
            return try exportJSON(snapshot: snap, daysWindow: daysWindow, providerFilter: providerFilter, deviceFilter: deviceFilter)
        case .sessionsCSV:
            return exportSessionsCSV(snapshot: snap)
        case .projectsCSV:
            return exportProjectsCSV(snapshot: snap)
        case .modelsCSV:
            return exportModelsCSV(snapshot: snap)
        case .dailyCSV:
            return exportSeriesCSV(snapshot: snap, daysWindow: daysWindow)
        case .markdown:
            return Data(markdownReport(snapshot: snap, daysWindow: daysWindow, providerFilter: providerFilter).utf8)
        }
    }

    static func exportJSON(
        snapshot snap: DashboardSnapshot,
        daysWindow: DaysWindow,
        providerFilter: ProviderFilter,
        deviceFilter: String
    ) throws -> Data {
        let payload: [String: Any] = [
            "timezone": "UTC+8",
            "generated_at": ISO8601DateFormatter().string(from: snap.generatedAt),
            "window": daysWindow.longLabel,
            "provider": providerFilter.rawValue,
            "device_filter": deviceFilter,
            "matched_sessions": snap.matchedSessions,
            "cost_is_estimate": true,
            "cost_disclaimer": CostEstimateCopy.summary,
            "cost_formula": CostEstimateCopy.formula,
            "summary": bucketJSON(snap.summary),
            "today": bucketJSON(snap.today),
            "codex": bucketJSON(snap.codexBucket),
            "antigravity": bucketJSON(snap.agyBucket),
            "claude": bucketJSON(snap.claudeBucket),
            "gemini_cli": bucketJSON(snap.geminiCLIBucket),
            "daily_series": snap.dailySeries.map { d in
                [
                    "date": d.dateString,
                    "codex_tokens": d.codexTokens,
                    "antigravity_tokens": d.agyTokens,
                    "claude_tokens": d.claudeTokens,
                    "gemini_cli_tokens": d.geminiCLITokens,
                    "metrics": bucketJSON(d.bucket)
                ]
            },
            "projects": snap.projects.map {
                [
                    "project": $0.project,
                    "path": safePath($0.projectPath),
                    "providers": $0.providers,
                    "sessions": $0.sessionCount,
                    "metrics": bucketJSON($0.bucket)
                ]
            },
            "models": snap.models.map {
                [
                    "provider": $0.provider,
                    "model": $0.model,
                    "metrics": bucketJSON($0.bucket)
                ]
            }
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    static func exportSessionsCSV(snapshot snap: DashboardSnapshot) -> Data {
        var rows: [[String]] = [[
            "最近活跃(UTC+8)", "来源", "标签", "项目", "项目路径", "Git分支", "会话标题", "会话ID",
            "设备", "主要模型", "自动/子代理", "调用次数", "总Token", "新增输入", "缓存读取",
            "缓存写入", "输出", "推理", "峰值上下文", "上下文窗口", "缓存命中率%", "API成本估算USD(非账单)"
        ]]
        let iso = DateFormatter()
        iso.calendar = Formatters.calendarUTC8
        iso.timeZone = Formatters.tzUTC8
        iso.dateFormat = "yyyy-MM-dd HH:mm:ss"

        for s in snap.sessions {
            rows.append([
                csvField(iso.string(from: s.updatedAt)),
                csvField(s.provider),
                csvField(s.sourceTag),
                csvField(s.project, guardFormula: true),
                csvField(safePath(s.projectPath), guardFormula: true),
                csvField(s.gitBranch, guardFormula: true),
                csvField(GistSyncService.redactTitle(s.title), guardFormula: true),
                csvField(s.sessionId),
                csvField(s.deviceName, guardFormula: true),
                csvField(s.primaryModel),
                csvField(s.isAutomated ? (s.isSubagent ? "subagent" : "auto-review") : "normal"),
                "\(s.calls)",
                "\(s.totalTokens)",
                "\(s.bucket.uncachedInput)",
                "\(s.bucket.cacheRead)",
                "\(s.bucket.cacheWrite)",
                "\(s.bucket.output)",
                "\(s.bucket.reasoning)",
                "\(s.peakContextTokens)",
                "\(s.contextWindow)",
                String(format: "%.2f", s.bucket.cacheHitRate),
                String(format: "%.4f", s.bucket.estCostUSD)
            ])
        }
        return encodeCSV(rows)
    }

    static func exportProjectsCSV(snapshot snap: DashboardSnapshot) -> Data {
        var rows: [[String]] = [[
            "项目", "项目路径", "来源", "会话数", "调用次数", "总Token",
            "新增输入", "缓存读取", "缓存写入", "输出", "推理", "缓存命中率%", "API成本估算USD(非账单)"
        ]]
        for p in snap.projects {
            rows.append([
                csvField(p.project, guardFormula: true),
                csvField(safePath(p.projectPath), guardFormula: true),
                csvField(p.providers.joined(separator: "+")),
                "\(p.sessionCount)",
                "\(p.calls)",
                "\(p.totalTokens)",
                "\(p.bucket.uncachedInput)",
                "\(p.bucket.cacheRead)",
                "\(p.bucket.cacheWrite)",
                "\(p.bucket.output)",
                "\(p.bucket.reasoning)",
                String(format: "%.2f", p.hitRate),
                String(format: "%.4f", p.cost)
            ])
        }
        return encodeCSV(rows)
    }

    static func exportModelsCSV(snapshot snap: DashboardSnapshot) -> Data {
        var rows: [[String]] = [[
            "来源", "模型", "调用次数", "总Token", "新增输入", "缓存读取",
            "缓存写入", "输出", "推理", "缓存命中率%", "API成本估算USD(非账单)"
        ]]
        for m in snap.models {
            rows.append([
                csvField(m.provider),
                csvField(m.model, guardFormula: true),
                "\(m.calls)",
                "\(m.totalTokens)",
                "\(m.bucket.uncachedInput)",
                "\(m.bucket.cacheRead)",
                "\(m.bucket.cacheWrite)",
                "\(m.bucket.output)",
                "\(m.bucket.reasoning)",
                String(format: "%.2f", m.hitRate),
                String(format: "%.4f", m.cost)
            ])
        }
        return encodeCSV(rows)
    }

    static func exportSeriesCSV(snapshot snap: DashboardSnapshot, daysWindow: DaysWindow) -> Data {
        if daysWindow == .d1 {
            var rows: [[String]] = [[
                "时段(UTC+8)", "总Token", "Codex", "Antigravity", "ClaudeCode", "GeminiCLI",
                "调用次数", "新增输入", "缓存读取", "输出", "API成本估算USD(非账单)"
            ]]
            for h in snap.hourly {
                rows.append([
                    csvField(h.rangeLabel),
                    "\(h.bucket.totalTokens)",
                    "\(h.codexTokens)",
                    "\(h.agyTokens)",
                    "\(h.claudeTokens)",
                    "\(h.geminiCLITokens)",
                    "\(h.bucket.calls)",
                    "\(h.bucket.uncachedInput)",
                    "\(h.bucket.cacheRead)",
                    "\(h.bucket.output)",
                    String(format: "%.4f", h.bucket.estCostUSD)
                ])
            }
            return encodeCSV(rows)
        } else {
            var rows: [[String]] = [[
                "日期(UTC+8)", "总Token", "Codex", "Antigravity", "ClaudeCode", "GeminiCLI",
                "调用次数", "新增输入", "缓存读取", "输出", "API成本估算USD(非账单)"
            ]]
            for d in snap.dailySeries {
                rows.append([
                    csvField(d.dateString),
                    "\(d.bucket.totalTokens)",
                    "\(d.codexTokens)",
                    "\(d.agyTokens)",
                    "\(d.claudeTokens)",
                    "\(d.geminiCLITokens)",
                    "\(d.bucket.calls)",
                    "\(d.bucket.uncachedInput)",
                    "\(d.bucket.cacheRead)",
                    "\(d.bucket.output)",
                    String(format: "%.4f", d.bucket.estCostUSD)
                ])
            }
            return encodeCSV(rows)
        }
    }

    static func markdownReport(
        snapshot snap: DashboardSnapshot,
        daysWindow: DaysWindow,
        providerFilter: ProviderFilter
    ) -> String {
        let s = snap.summary
        var lines: [String] = []
        lines.append("# Token 用量报表（\(daysWindow.longLabel) · \(providerFilter.label)）")
        lines.append("")
        lines.append("- 生成时间：\(Formatters.dayFormatter.string(from: snap.generatedAt)) \(Formatters.timeOnly.string(from: snap.generatedAt)) (UTC+8)")
        lines.append("- 总 Token：**\(Formatters.tokens(s.totalTokens))**（\(Formatters.integer(s.calls)) 次调用 · \(snap.matchedSessions) 个会话）")
        lines.append("- 缓存命中率：**\(Formatters.percent(s.cacheHitRate))**（预计净省 ≈\(Formatters.usd(s.cacheSavingsUSD))，非实际账单）")
        lines.append("- 等效 API 成本估算：**≈\(Formatters.usd(s.estCostUSD))**（按公开参考单价折算，非实际账单）")
        lines.append("")
        lines.append("> **成本估算口径**：\(CostEstimateCopy.summary)\(CostEstimateCopy.formula)。")
        lines.append("")

        let sources: [(String, UsageBucket, Int)] = [
            ("OpenAI · Codex", snap.codexBucket, snap.codexSessionCount),
            ("Google · Antigravity", snap.agyBucket, snap.agySessionCount),
            ("Anthropic · Claude Code", snap.claudeBucket, snap.claudeSessionCount),
            ("Google · Gemini CLI", snap.geminiCLIBucket, snap.geminiCLISessionCount)
        ].filter { $0.1.totalTokens > 0 || $0.2 > 0 }

        if !sources.isEmpty {
            lines.append("## 来源构成")
            lines.append("")
            lines.append("| 来源 | 会话数 | 调用次数 | 总 Token | 缓存命中率 | API 成本估算(非账单) |")
            lines.append("| --- | ---: | ---: | ---: | ---: | ---: |")
            for (name, b, cnt) in sources {
                lines.append("| \(name) | \(cnt) | \(Formatters.integer(b.calls)) | \(Formatters.tokens(b.totalTokens)) | \(Formatters.percent(b.cacheHitRate)) | ≈\(Formatters.usd(b.estCostUSD)) |")
            }
            lines.append("")
        }

        let topProjects = Array(snap.projects.prefix(10))
        if !topProjects.isEmpty {
            lines.append("## 活跃项目 Top \(topProjects.count)")
            lines.append("")
            lines.append("| 项目 | 会话数 | 调用次数 | 总 Token | 缓存命中率 | API 成本估算(非账单) |")
            lines.append("| --- | ---: | ---: | ---: | ---: | ---: |")
            for p in topProjects {
                let cleanProj = p.project.replacingOccurrences(of: "|", with: "\\|")
                lines.append("| \(cleanProj) | \(p.sessionCount) | \(Formatters.integer(p.calls)) | \(Formatters.tokens(p.totalTokens)) | \(Formatters.percent(p.hitRate)) | ≈\(Formatters.usd(p.cost)) |")
            }
            lines.append("")
        }

        let topModels = Array(snap.models.prefix(10))
        if !topModels.isEmpty {
            lines.append("## 主要模型 Top \(topModels.count)")
            lines.append("")
            lines.append("| 来源 | 模型 | 调用次数 | 总 Token | 缓存命中率 | API 成本估算(非账单) |")
            lines.append("| --- | --- | ---: | ---: | ---: | ---: |")
            for m in topModels {
                let cleanMod = m.model.replacingOccurrences(of: "|", with: "\\|")
                lines.append("| \(m.provider) | \(cleanMod) | \(Formatters.integer(m.calls)) | \(Formatters.tokens(m.totalTokens)) | \(Formatters.percent(m.hitRate)) | ≈\(Formatters.usd(m.cost)) |")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }
}
