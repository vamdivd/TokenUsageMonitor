import SwiftUI

/// Inspect a window without opening (or resizing) a second popover.
struct QuotaInspection: View {
    let status: QuotaStatus
    let cycle: QuotaCycle?
    private var tint: Color { status.id.pool.tint }

    var body: some View {
        let value = status.reading
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Dot(color: tint, size: 8)
                Text(status.id.name).font(.headline)
                Spacer()
                Text(value.age == .fresh ? "最后读数" : "上次读数")
                    .foregroundStyle(.secondary)
                Text(value.stamp).fontWeight(.medium)
            }
            if let time = value.timeFraction, let pace = value.paceText {
                HStack {
                    Text("额度剩 \(value.label)").foregroundStyle(tint)
                    Spacer()
                    Text("时间剩 " + Formatters.percent(time * 100, digits: 1))
                }
                .font(.system(size: 15, weight: .bold, design: .rounded))
                Text(pace).foregroundStyle(status.fast ? Color.orange : .secondary)
            } else if value.age == .expired {
                Text("上轮已结束，等待本轮首次读数。")
            } else if value.age == .stale {
                Text("上次剩余 \(value.label) · 已暂停预测").font(.headline)
            } else {
                Text(status.outcome).font(.headline)
            }
            Divider()
            if status.id.pool == .codex, let speed = cycle?.localSpeed {
                metric("本机原始 Token", Formatters.integer(Int(speed.rawTokens)))
                metric("快速模式占比", speed.fastLabel)
                metric("本机折算 Token", speed.roundedAmount.map { Formatters.integer(Int($0)) } ?? "模式或倍率不全")
            } else if let cycle {
                metric("本机 Token", Formatters.integer(Int(cycle.localTokens)))
                metric("已同步设备", Formatters.integer(Int(cycle.peerTokens)))
                metric("共记录 Token", Formatters.integer(Int(cycle.recordedTokens)))
            } else {
                Text("暂无本轮 Token 记录").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let reset = value.reset {
                metric("重置时间 · 北京", Formatters.dateTimeShort.string(from: reset))
            } else {
                Text(value.age == .expired ? "等待服务端更新" : "尚无固定重置时间").foregroundStyle(.secondary)
            }
        }
        .font(.callout).lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
        .padding(.horizontal, 6).padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private func metric(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).fontWeight(.semibold)
        }
    }
}

struct QuotaTrendView: View {
    let slot: QuotaSlot
    let status: QuotaStatus?
    @ViewState private var cursor: CGFloat?
    private var tint: Color { slot.pool.tint }

    var body: some View {
        VStack(spacing: 7) {
            if let status, let reset = status.reading.reset, !status.points.isEmpty {
                let start = reset.addingTimeInterval(-slot.period.duration)
                let inspected = cursor.flatMap { fraction in
                    let target = start.addingTimeInterval(Double(fraction) * slot.period.duration)
                    return status.points.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }
                }
                HStack(spacing: 6) {
                    Dot(color: tint, size: 6)
                    Text((status.reading.age == .fresh ? "剩余 " : "上次余 ") + status.reading.label)
                        .font(.callout.bold()).foregroundStyle(tint)
                    if status.atReset == nil, status.reading.age == .fresh {
                        Text(Formatters.timeOnly.string(from: status.reading.observedAt))
                    }
                    Spacer(minLength: 1)
                    sampleLine(.secondary, dash: [4, 3])
                    Text("匀速")
                    if status.atReset != nil {
                        sampleLine(tint, dash: [1.5, 3])
                        Text("预计")
                    }
                }
                .foregroundStyle(.secondary)
                graph(status, from: start, to: reset, highlight: inspected)
                HStack {
                    Text(axisTime(start))
                    Spacer()
                    Text(axisTime(reset) + " 重置")
                }
                .foregroundStyle(.secondary).padding(.leading, 33)
                Divider()
                HStack(spacing: 5) {
                    if let point = inspected {
                        Image(systemName: "scope").foregroundStyle(tint)
                        Text(Formatters.dateTimeShort.string(from: point.date))
                        Spacer()
                        Text("实测剩余 " + Formatters.percent(point.remaining)).fontWeight(.medium)
                    } else {
                        Image(systemName: status.fast ? "gauge.with.dots.needle.67percent" : "clock")
                            .foregroundStyle(status.fast ? Color.orange : .secondary)
                        Text(status.outcome).fontWeight(.medium)
                        Spacer(minLength: 0)
                    }
                }
                .font(.callout).frame(height: 18)
            } else {
                Spacer(minLength: 0)
                Image(systemName: "chart.xyaxis.line").font(.system(size: 25)).foregroundStyle(.secondary)
                Text(status?.outcome ?? "暂无独立的 \(slot.period.tag) 读数").font(.headline)
                Text(status == nil ? "收到独立额度读数后自动显示" :
                    (status?.reading.age == .expired ? "收到本轮读数后自动更新" : "有明确的重置时间后开始记录曲线"))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.76)
        .padding(.horizontal, 6).padding(.vertical, 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHint("实线为实测剩余额度，长时间缺少读数会断开。灰色虚线是匀速参考，彩色点线按近期速度估算。")
    }

    private func axisTime(_ date: Date) -> String {
        let month = slot.period == .weekly ? Formatters.monthDayShort.string(from: date) + " " : ""
        return month + Formatters.timeOnly.string(from: date)
    }

    private func sampleLine(_ color: Color, dash: [CGFloat]) -> some View {
        Path { path in
            path.move(to: .init(x: 0, y: 3))
            path.addLine(to: .init(x: 15, y: 3))
        }.stroke(color, style: .init(lineWidth: 1.5, lineCap: .round, dash: dash)).frame(width: 15, height: 6)
    }

    private func graph(_ status: QuotaStatus, from start: Date, to reset: Date,
                       highlight: QuotaTrace.Point?) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .trailing, spacing: 0) {
                Text("100%")
                Spacer()
                Text("50%")
                Spacer()
                Text("0%")
            }
            .font(.system(size: 10, design: .rounded)).foregroundStyle(.secondary).frame(width: 28, alignment: .trailing)
            GeometryReader { geometry in
                plot(status, start: start, reset: reset, highlight: highlight)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location): cursor = (location.x - 6) / max(1, geometry.size.width - 12)
                        case .ended: cursor = nil
                        }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(slot.name)，实测 \(status.points.count) 个点，最后读数 \(status.reading.stamp)，剩余 \(status.reading.label)")
    }

    private func plot(_ status: QuotaStatus, start: Date, reset: Date, highlight: QuotaTrace.Point?) -> some View {
        Canvas { context, size in
            func xy(_ date: Date, _ remaining: Double) -> CGPoint {
                let x = date.timeIntervalSince(start) / slot.period.duration
                return CGPoint(x: 6 + (size.width - 12) * min(1, max(0, x)),
                               y: 7 + (size.height - 14) * (1 - remaining / 100))
            }
            func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ weight: CGFloat, _ dash: [CGFloat] = []) {
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                context.stroke(path, with: .color(color), style: .init(lineWidth: weight, lineCap: .round, dash: dash))
            }
            func dot(_ point: CGPoint, _ radius: CGFloat, _ color: Color) {
                let box = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
                context.fill(Path(ellipseIn: box), with: .color(color))
            }
            for level in [0.0, 50, 100] {
                line(xy(start, level), xy(reset, level), .primary.opacity(0.13), 0.8)
            }
            line(xy(start, 100), xy(reset, 0), .secondary.opacity(0.78), 1.4, [4, 4])
            var previous: QuotaTrace.Point?
            for reading in status.points {
                let p = xy(reading.date, reading.remaining)
                if let before = previous, before.segment == reading.segment {
                    line(xy(before.date, before.remaining), p, tint, 2.4)
                } else {
                    dot(p, 2.2, tint)
                }
                previous = reading
            }
            if let last = previous {
                let p = xy(last.date, last.remaining)
                if let level = status.atReset {
                    let target = xy(status.exhaust ?? reset, level)
                    line(p, target, tint, 1.8, [1.5, 4])
                    dot(target, 2.5, tint)
                }
                dot(p, 7, tint.opacity(0.18))
                dot(p, 3.5, tint)
            }
            if let highlight {
                let p = xy(highlight.date, highlight.remaining)
                line(xy(highlight.date, 0), xy(highlight.date, 100), .secondary, 1)
                dot(p, 5, .primary)
                dot(p, 3.5, tint)
            }
        }
    }
}
