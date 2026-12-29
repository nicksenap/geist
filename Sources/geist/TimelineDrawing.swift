import AppKit
import GeistCore

private typealias Metrics = TimelineMetrics

extension TimelineView {
    private static let dayFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM"
        return formatter
    }()

    private func styled(_ string: String, _ color: NSColor, size: CGFloat = 11, weight: NSFont.Weight = .regular) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return NSAttributedString(
            string: string,
            attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: paragraph])
    }

    private func vertical(_ context: CGContext, at x: CGFloat, from top: CGFloat, _ color: NSColor) {
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1)
        context.move(to: CGPoint(x: x.rounded() + 0.5, y: top))
        context.addLine(to: CGPoint(x: x.rounded() + 0.5, y: bounds.height))
        context.strokePath()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        refitIfResized()
        Theme.paneNS.setFill()
        context.fill(bounds)
        drawGrid(context)
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: Metrics.header, width: bounds.width, height: bounds.height - Metrics.header))
        var y = Metrics.header - scrollY
        y = drawSessions(context, from: y)
        y = drawEpisodes(context, from: y)
        drawRows(context, from: y)
        context.restoreGState()
        drawFrame(context)
    }

    private func drawFrame(_ context: CGContext) {
        context.setStrokeColor(Theme.strokeNS.cgColor)
        context.setLineWidth(1)
        context.move(to: CGPoint(x: Metrics.gutter + 0.5, y: 0))
        context.addLine(to: CGPoint(x: Metrics.gutter + 0.5, y: bounds.height))
        context.move(to: CGPoint(x: 0, y: Metrics.header + 0.5))
        context.addLine(to: CGPoint(x: bounds.width, y: Metrics.header + 0.5))
        context.strokePath()
    }

    // MARK: grid

    private func drawGrid(_ context: CGContext) {
        let calendar = Calendar.current
        let dayWidth = CGFloat(86400 / secondsPerPoint)
        let labelEvery = max(1, Int((70 / dayWidth).rounded(.up)))
        var day = calendar.startOfDay(for: Date(timeIntervalSince1970: time(Metrics.gutter)))
        var count = 0
        while x(day.timeIntervalSince1970) < bounds.width {
            let dayX = x(day.timeIntervalSince1970)
            if dayX >= Metrics.gutter { vertical(context, at: dayX, from: 0, Theme.strokeNS) }
            if count % labelEvery == 0 { drawDayLabel(context, day, at: dayX) }
            if dayWidth > 420 { drawHours(context, of: day, dayWidth: dayWidth) }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
            count += 1
        }
        let now = x(Date().timeIntervalSince1970)
        if now > Metrics.gutter, now < bounds.width {
            vertical(context, at: now, from: Metrics.header, NSColor.systemRed.withAlphaComponent(0.7))
        }
    }

    private func drawDayLabel(_ context: CGContext, _ day: Date, at dayX: CGFloat) {
        context.saveGState()
        context.clip(to: plot)
        styled(Self.dayFormat.string(from: day), Theme.secondaryNS).draw(at: CGPoint(x: max(dayX, Metrics.gutter) + 5, y: 6))
        context.restoreGState()
    }

    private func drawHours(_ context: CGContext, of day: Date, dayWidth: CGFloat) {
        let step = dayWidth > 1600 ? 1 : (dayWidth > 800 ? 3 : 6)
        for hour in stride(from: step, to: 24, by: step) {
            let hourX = x(day.timeIntervalSince1970 + Double(hour) * 3600)
            guard hourX > Metrics.gutter, hourX < bounds.width else { continue }
            vertical(context, at: hourX, from: Metrics.header, Theme.strokeNS.withAlphaComponent(0.045))
            styled(String(format: "%02d:00", hour), Theme.secondaryNS.withAlphaComponent(0.7), size: 10).draw(
                at: CGPoint(x: hourX + 4, y: 8))
        }
    }

    // MARK: bars

    private func drawSection(_ title: String, _ count: Int, at y: CGFloat) {
        styled("\(title)  \(count)", Theme.secondaryNS, weight: .medium).draw(at: CGPoint(x: 12, y: y + 5))
    }

    private func drawSessions(_ context: CGContext, from top: CGFloat) -> CGFloat {
        guard !lanes.isEmpty else { return top }
        drawSection("Agent sessions", lanes.reduce(0) { $0 + $1.count }, at: top)
        var y = top + Metrics.section
        for lane in lanes {
            if y > -Metrics.lane, y < bounds.height {
                for bar in lane { drawBar(context, bar, Style.color("session"), at: y) }
            }
            y += Metrics.lane
        }
        return y + Metrics.sectionGap
    }

    private func drawEpisodes(_ context: CGContext, from top: CGFloat) -> CGFloat {
        guard !data.episodes.isEmpty else { return top }
        drawSection("On screen", data.episodes.count, at: top)
        for bar in data.episodes { drawBar(context, bar, .systemGray, at: top + Metrics.section) }
        return top + Metrics.section + Metrics.lane + Metrics.sectionGap
    }

    private func drawBar(_ context: CGContext, _ bar: Timeline.Bar, _ color: NSColor, at y: CGFloat) {
        let left = x(bar.start)
        let right = max(x(bar.end), left + 4)
        guard right > Metrics.gutter, left < bounds.width else { return }
        let rect = CGRect(x: left, y: y + (Metrics.lane - Metrics.bar) / 2, width: right - left, height: Metrics.bar)
        let isSelected = bar.node != nil && bar.node == selected
        context.saveGState()
        context.clip(to: plot)
        context.setFillColor(color.withAlphaComponent(isSelected ? 1 : 0.55).cgColor)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: min(4, rect.width / 2), cornerHeight: 4, transform: nil))
        context.fillPath()
        if isSelected {
            context.setStrokeColor(Theme.textNS.cgColor)
            context.setLineWidth(1.5)
            context.addPath(CGPath(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerWidth: 5, cornerHeight: 5, transform: nil))
            context.strokePath()
        }
        drawBarTitle(bar.title, rect, isSelected ? .white : Theme.textNS)
        context.restoreGState()
    }

    private func drawBarTitle(_ title: String, _ rect: CGRect, _ inside: NSColor) {
        if rect.width > Metrics.wideBar {
            let left = max(rect.minX, Metrics.gutter) + 6
            styled(title, inside).draw(in: CGRect(x: left, y: rect.minY + 2, width: rect.maxX - left - 4, height: 14))
        } else if labelsBesideBars {
            styled(title, Theme.textNS.withAlphaComponent(0.85)).draw(
                in: CGRect(x: rect.maxX + 5, y: rect.minY + 2, width: 220, height: 14))
        }
    }

    // MARK: rows

    private func drawRows(_ context: CGContext, from top: CGFloat) {
        drawSection("Seen", rows.count, at: top)
        let first = top + Metrics.section
        for (i, row) in rows.enumerated() {
            let y = first + CGFloat(i) * Metrics.row
            guard y > Metrics.header - Metrics.row, y < bounds.height else { continue }
            drawRow(context, row, at: y, isHovered: i == hoverRow)
        }
    }

    private func drawRow(_ context: CGContext, _ row: Timeline.Row, at y: CGFloat, isHovered: Bool) {
        let node = row.node
        let isSelected = node.id == selected
        let middle = y + Metrics.row / 2
        let color = Style.color(node.kind)
        if isSelected || isHovered {
            (isSelected ? Theme.selectedNS : Theme.hoverNS).setFill()
            context.fill(CGRect(x: 4, y: y, width: bounds.width - 8, height: Metrics.row))
        }
        context.setFillColor(color.withAlphaComponent(node.isFinished ? 0.45 : 1).cgColor)
        context.fillEllipse(in: CGRect(x: 12, y: middle - 4, width: 8, height: 8))
        if node.isLater {
            context.setStrokeColor(Style.later.cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: CGRect(x: 9.5, y: middle - 6.5, width: 13, height: 13))
        }
        styled(
            node.name, Theme.textNS.withAlphaComponent(node.isFinished ? 0.55 : 0.95), size: 12, weight: isSelected ? .semibold : .regular
        )
        .draw(in: CGRect(x: 28, y: y + 3, width: Metrics.gutter - 36, height: 16))
        drawSightings(context, row.times, color.withAlphaComponent(node.isFinished ? 0.55 : 0.95), at: middle)
    }

    private func drawSightings(_ context: CGContext, _ times: [Double], _ color: NSColor, at middle: CGFloat) {
        context.saveGState()
        context.clip(to: plot)
        if let first = times.first, let last = times.last, last > first {
            context.setStrokeColor(color.withAlphaComponent(0.28).cgColor)
            context.setLineWidth(2)
            context.move(to: CGPoint(x: x(first), y: middle))
            context.addLine(to: CGPoint(x: x(last), y: middle))
            context.strokePath()
        }
        context.setFillColor(color.cgColor)
        for time in times {
            let dot = x(time)
            if dot > Metrics.gutter - 4, dot < bounds.width + 4 {
                context.fillEllipse(in: CGRect(x: dot - 3, y: middle - 3, width: 6, height: 6))
            }
        }
        context.restoreGState()
    }
}
