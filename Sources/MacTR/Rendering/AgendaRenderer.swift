// AgendaRenderer.swift — Clock, appointments and tasks
//
// Layout: clock | up next | tasks, with today's timeline along the bottom.

import AppKit
import CoreGraphics
import Foundation

final class AgendaRenderer: FrameRenderer, @unchecked Sendable {

    private let collector = AgendaCollector()
    private let weatherCollector = WeatherCollector()
    private var reusableCtx: CGContext?

    private static let timelineX: CGFloat = 40
    private static let timelineW = CGFloat(Layout.width) - 80
    private static let soft = CGColor(red: 1, green: 1, blue: 1, alpha: 0.74)
    /// Lighter than Color.red, which is hard to read on a daytime sky.
    private static let late = CGColor(red: 1, green: 0.58, blue: 0.54, alpha: 1)
    private static let faint = CGColor(red: 1, green: 1, blue: 1, alpha: 0.14)

    private let timeFormat = AgendaRenderer.formatter("jmm")
    private let hourFormat = AgendaRenderer.formatter("j")
    private let dateFormat = AgendaRenderer.formatter("EEEEMMMMd")
    private let weekdayFormat = AgendaRenderer.formatter("EEE")
    private let dayFormat = AgendaRenderer.formatter("MMMd")

    private static func formatter(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    func start() { collector.start(); weatherCollector.start() }
    func stop() { collector.stop(); weatherCollector.stop() }

    func render(rotate180: Bool) -> CGImage? {
        render(collector.agenda, weather: weatherCollector.weather, now: Date(), rotate180: rotate180)
    }

    func render(_ agenda: Agenda, weather: Weather?, now: Date, rotate180: Bool) -> CGImage? {
        let w = Layout.width, h = Layout.height
        if reusableCtx == nil {
            reusableCtx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let ctx = reusableCtx else { return nil }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        if rotate180 {
            ctx.translateBy(x: CGFloat(w), y: CGFloat(h))
            ctx.scaleBy(x: -1, y: -1)
        }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        let accent = SkyBackground.accent(weather, now: now)
        SkyBackground.draw(ctx, weather, now: now)
        drawClock(ctx, agenda, weather: weather, now: now, accent: accent)
        drawEvents(ctx, agenda, now: now, accent: accent)
        drawTasks(ctx, agenda, now: now, accent: accent)
        drawTimeline(ctx, agenda, now: now, accent: accent)
        return ctx.makeImage()
    }

    // MARK: - Clock

    private func drawClock(_ ctx: CGContext, _ agenda: Agenda, weather: Weather?, now: Date, accent: CGColor) {
        let half = timeFormat.dateFormat.contains("a")
        let hour = Calendar.current.component(.hour, from: now)
        let shownHour = half ? (hour + 11) % 12 + 1 : hour
        let time = String(format: half ? "%d:%02d" : "%02d:%02d",
                          shownHour, Calendar.current.component(.minute, from: now))

        // Fade the digits from white to the accent: draw them, then color only what was drawn.
        let font = Self.digits(190, .semibold)
        let width = Draw.textWidth(time, font: font)
        let area = CGRect(x: 36, y: 0, width: width, height: 228)
        ctx.saveGState()
        ctx.clip(to: area)
        ctx.beginTransparencyLayer(in: area, auxiliaryInfo: nil)
        Draw.text(ctx, time, x: 36, y: 0, font: font, color: Color.textW)
        ctx.setBlendMode(.sourceIn)
        if let gradient = CGGradient(colorsSpace: nil, colors: [Color.textW, accent] as CFArray,
                                     locations: [0.35, 1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 45), end: CGPoint(x: 0, y: 225),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()

        let sideX = 36 + width + 14
        if half {
            Draw.text(ctx, hour < 12 ? timeFormat.amSymbol : timeFormat.pmSymbol, x: sideX, y: 44,
                      font: Fonts.system(34, weight: .semibold), color: Self.soft)
        }
        Draw.text(ctx, String(format: "%02d", Calendar.current.component(.second, from: now)),
                  x: sideX, y: 146, font: Self.digits(50, .medium), color: accent)

        text(ctx, dateFormat.string(from: now), x: 46, y: 232, w: 490,
             font: Fonts.system(38, weight: .semibold), color: Color.textW)
        if let weather {
            // °F or °C, as set in System Settings.
            let temperature = Measurement(value: weather.temperature, unit: UnitTemperature.celsius)
                .formatted(.measurement(width: .narrow, usage: .weather, hidesScaleName: true,
                                        numberFormatStyle: .number.precision(.fractionLength(0))))
            Draw.rightText(ctx, temperature, rightX: 644, y: 232,
                           font: Fonts.system(38, weight: .semibold), color: accent)
        }

        let today = agenda.events.filter { $0.allDay && $0.start <= now && $0.end > now }
        if !today.isEmpty {
            text(ctx, "All day: " + today.map(\.title).joined(separator: ", "), x: 46, y: 286, w: 580,
                 font: Fonts.system(24), color: Self.soft)
        }
    }

    private static func digits(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let base = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    // MARK: - Up next

    private func drawEvents(_ ctx: CGContext, _ agenda: Agenda, now: Date, accent: CGColor) {
        let x = 700, w = 560
        header(ctx, "UP NEXT", x: x, accent: accent)
        if let problem = agenda.eventsProblem {
            return message(ctx, problem, x: x, w: w)
        }
        var coming = agenda.events.filter { !$0.allDay && $0.end > now }
        guard !coming.isEmpty else {
            return message(ctx, "Nothing scheduled this week", x: x, w: w)
        }
        // A meeting about to start matters more than the one still running.
        let main = coming.remove(at: coming.firstIndex {
            $0.start > now && $0.start.timeIntervalSince(now) <= 15 * 60
        } ?? 0)

        fill(ctx, CGRect(x: x, y: 72, width: 7, height: 92), radius: 3.5, main.color)
        text(ctx, main.title, x: x + 24, y: 66, w: w - 24,
             font: Fonts.system(40, weight: .semibold), color: Color.textW)
        let running = main.start <= now
        let status = running ? "Now, \(Self.duration(main.end.timeIntervalSince(now))) left"
            : isToday(main.start, now) ? "In \(Self.duration(main.start.timeIntervalSince(now)))"
            : day(main.start, now)
        let statusFont = Fonts.system(27, weight: .semibold)
        Draw.text(ctx, status, x: x + 24, y: 122, font: statusFont, color: accent)
        let detailX = x + 24 + Draw.textWidth(status, font: statusFont) + 18
        let times = "\(timeFormat.string(from: main.start)) – \(timeFormat.string(from: main.end))"
        text(ctx, times + (main.place.map { "  ·  \($0)" } ?? ""), x: detailX, y: 124, w: x + w - detailX,
             font: Fonts.system(25), color: Self.soft)

        for (i, event) in coming.prefix(3).enumerated() {
            let y = 190 + i * 48
            let when = isToday(event.start, now) || event.start < now
                ? timeFormat.string(from: event.start)
                : "\(weekdayFormat.string(from: event.start)) \(timeFormat.string(from: event.start))"
            fill(ctx, CGRect(x: x, y: y + 3, width: 7, height: 28), radius: 3.5, event.color)
            Draw.text(ctx, when, x: x + 24, y: y, font: Self.digits(26, .regular), color: Self.soft)
            text(ctx, event.title, x: x + 210, y: y, w: w - 210, font: Fonts.system(27), color: Color.textW)
        }
    }

    // MARK: - Tasks

    private func drawTasks(_ ctx: CGContext, _ agenda: Agenda, now: Date, accent: CGColor) {
        let x = 1330, w = 550, rows = 5
        header(ctx, "TASKS", x: x, accent: accent)
        if let problem = agenda.tasksProblem {
            return message(ctx, problem, x: x, w: w)
        }
        guard !agenda.tasks.isEmpty else {
            return message(ctx, "All done", x: x, w: w)
        }
        if agenda.tasks.count > rows {
            Draw.rightText(ctx, "+\(agenda.tasks.count - rows) more", rightX: x + w, y: 30,
                           font: Fonts.system(22), color: Self.soft)
        }
        for (i, task) in agenda.tasks.prefix(rows).enumerated() {
            let y = 72 + i * 53
            ctx.setStrokeColor(task.color)
            ctx.setLineWidth(3)
            ctx.strokeEllipse(in: CGRect(x: x + 2, y: y + 5, width: 24, height: 24))

            var room = w - 44
            if let due = task.due {
                let late = task.hasTime ? due < now : due < Calendar.current.startOfDay(for: now)
                let label = isToday(due, now) ? (task.hasTime ? timeFormat.string(from: due) : "Today")
                    : day(due, now)
                let font = Fonts.system(23, weight: late ? .semibold : .regular)
                Draw.rightText(ctx, label, rightX: x + w, y: y + 3, font: font,
                               color: late ? Self.late : Self.soft)
                room -= Draw.textWidth(label, font: font) + 18
            }
            text(ctx, task.title, x: x + 44, y: y, w: room, font: Fonts.system(27), color: Color.textW)
        }
    }

    // MARK: - Timeline

    private func drawTimeline(_ ctx: CGContext, _ agenda: Agenda, now: Date, accent: CGColor) {
        let cal = Calendar.current
        let midnight = cal.startOfDay(for: now)
        guard let dayEnd = cal.date(byAdding: .day, value: 1, to: midnight) else { return }
        let events = agenda.events.filter { !$0.allDay && $0.start < dayEnd && $0.end > midnight }

        // 6 AM to midnight, or earlier when something happens earlier.
        let firstHour = events.map { cal.component(.hour, from: max($0.start, midnight)) }
            .reduce(min(6, cal.component(.hour, from: now)), min)
        guard let dayStart = cal.date(bySettingHour: firstHour, minute: 0, second: 0, of: now) else { return }
        let scale = Self.timelineW / CGFloat(dayEnd.timeIntervalSince(dayStart))
        func position(_ date: Date) -> CGFloat {
            Self.timelineX + CGFloat(min(max(date, dayStart), dayEnd).timeIntervalSince(dayStart)) * scale
        }

        let top: CGFloat = 378, height: CGFloat = 78
        fill(ctx, CGRect(x: Self.timelineX, y: top, width: Self.timelineW, height: height),
             radius: 14, CGColor(red: 1, green: 1, blue: 1, alpha: 0.05))
        for hour in firstHour..<24 {
            guard let date = cal.date(bySettingHour: hour, minute: 0, second: 0, of: now) else { continue }
            let x = position(date)
            if hour > firstHour {
                Draw.line(ctx, from: CGPoint(x: x, y: top), to: CGPoint(x: x, y: top + height), color: Self.faint)
            }
            Draw.text(ctx, hourFormat.string(from: date), x: Int(x) + 2, y: Int(top) - 27,
                      font: Fonts.system(19), color: Self.soft)
        }

        let lanes = Self.lanes(events)
        let laneH = (height - 8) / CGFloat((lanes.max() ?? 0) + 1)
        for (event, lane) in zip(events, lanes) {
            let x = position(event.start) + 1
            let rect = CGRect(x: x, y: top + 4 + CGFloat(lane) * laneH,
                              width: max(position(event.end) - x - 1, 8), height: laneH - 2)
            let past = event.end <= now
            fill(ctx, rect, radius: min(8, laneH / 4), event.color.copy(alpha: past ? 0.22 : 0.62) ?? event.color)
            if rect.width > 50, laneH > 22 {
                text(ctx, event.title, x: Int(x) + 9, y: Int(rect.midY) - 12, w: Int(rect.width) - 14,
                     font: Fonts.system(19, weight: .semibold), color: past ? Self.soft : Color.textW)
            }
        }

        let nowX = position(now)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 14, color: accent)
        fill(ctx, CGRect(x: nowX - 2, y: top - 6, width: 4, height: height + 12), radius: 2, Color.textW)
        ctx.fillEllipse(in: CGRect(x: nowX - 7, y: top - 12, width: 14, height: 14))
        ctx.restoreGState()
    }

    /// Row for each event (sorted by start) so that overlapping ones do not cover each other.
    static func lanes(_ events: [AgendaEvent]) -> [Int] {
        var ends: [Date] = []
        return events.map { event in
            if let free = ends.firstIndex(where: { $0 <= event.start }) {
                ends[free] = event.end
                return free
            }
            ends.append(event.end)
            return ends.count - 1
        }
    }

    // MARK: - Helpers

    private func header(_ ctx: CGContext, _ title: String, x: Int, accent: CGColor) {
        Draw.text(ctx, title, x: x, y: 28, font: Fonts.system(24, weight: .bold), color: accent)
    }

    private func message(_ ctx: CGContext, _ string: String, x: Int, w: Int) {
        text(ctx, string, x: x, y: 76, w: w, lines: 3, font: Fonts.system(29), color: Self.soft)
    }

    private func fill(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat, _ color: CGColor) {
        ctx.setFillColor(color)
        let r = min(radius, rect.width / 2, rect.height / 2)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.fillPath()
    }

    /// Text cut with "…" at width `w`. `Draw.text` has no limit.
    private func text(_ ctx: CGContext, _ string: String, x: Int, y: Int, w: Int, lines: Int = 1,
                      font: NSFont, color: CGColor) {
        guard w > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (string as NSString).draw(
            with: NSRect(x: x, y: y, width: w, height: Int(font.pointSize * 1.3) * lines),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: font, .foregroundColor: NSColor(cgColor: color) ?? .white,
                         .paragraphStyle: style])
        NSGraphicsContext.restoreGraphicsState()
    }

    private func isToday(_ date: Date, _ now: Date) -> Bool {
        Calendar.current.isDate(date, inSameDayAs: now)
    }

    /// "Tomorrow", "Wed" within the coming week, otherwise "Jan 14".
    private func day(_ date: Date, _ now: Date) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 0
        return days == 1 ? "Tomorrow"
            : (2..<7).contains(days) ? weekdayFormat.string(from: date) : dayFormat.string(from: date)
    }

    /// Rounded up, so a meeting never says "0 min" before it starts.
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded(.up))
        let (h, m) = (minutes / 60, minutes % 60)
        return h == 0 ? "\(m) min" : m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    // MARK: - Sample (for --snapshot --agenda, no Calendar access needed)

    /// `sky`: temperature °C, humidity %, rain mm/h, clouds %, wind km/h. Snows below 1 °C.
    func renderSample(hour: Int, sky: [Double]) -> CGImage? {
        let cal = Calendar.current
        let midnight = cal.startOfDay(for: Date())
        func at(_ hours: Double) -> Date { midnight.addingTimeInterval(hours * 3600) }
        func event(_ title: String, _ from: Double, _ to: Double, _ color: CGColor,
                   place: String? = nil, allDay: Bool = false) -> AgendaEvent {
            AgendaEvent(title: title, start: at(from), end: at(to), allDay: allDay, place: place, color: color)
        }
        let events = [
            event("Company holiday", 0, 24, Color.green, allDay: true),
            event("Gym", 7, 8, Color.green),
            event("Team standup", 9.5, 10, Color.blue, place: "Zoom"),
            event("Design review with a very long title that has to be cut", 11, 12.5, Color.purple, place: "Room 4"),
            event("Lunch with Sam", 12, 13, Color.orange),
            event("1:1", 14.5, 15, Color.blue),
            event("Dentist", 16, 17, Color.red, place: "Main Street 12"),
            event("Planning", 34, 35, Color.blue),
        ]
        let tasks = [
            AgendaTask(title: "Pay the electricity bill", due: at(-48), hasTime: false, color: Color.red),
            AgendaTask(title: "Send the slides", due: at(15), hasTime: true, color: Color.blue),
            AgendaTask(title: "Book flights for the spring trip to Lisbon", due: at(0), hasTime: false, color: Color.orange),
            AgendaTask(title: "Renew passport", due: at(72), hasTime: false, color: Color.purple),
            AgendaTask(title: "Read chapter 4", due: nil, hasTime: false, color: Color.green),
            AgendaTask(title: "Call the bank", due: nil, hasTime: false, color: Color.green),
        ]
        precondition(Self.lanes(events.filter { !$0.allDay }) == [0, 0, 0, 1, 0, 0, 0])
        precondition(Self.duration(1) == "1 min" && Self.duration(3600) == "1 h" && Self.duration(5400) == "1 h 30 min")
        let weather = sky.count != 5 ? nil : Weather(
            temperature: sky[0], humidity: sky[1], precipitation: sky[2], snowing: sky[0] < 1,
            clouds: sky[3], wind: sky[4], sunrise: at(7.2), sunset: at(17))
        return render(Agenda(events: events, tasks: tasks), weather: weather, now: at(Double(hour) + 0.79), rotate180: false)
    }
}
