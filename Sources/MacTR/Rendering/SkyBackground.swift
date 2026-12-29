// SkyBackground.swift — Agenda background that follows the sky outside
//
// Time of day: sky color. Clouds: grayer, with drifting clouds. Temperature: blue or
// amber glow. Humidity: mist at the bottom. Rain and snow: streaks and flakes. Wind:
// slant, drift speed and wisps. Colors stay dark enough for white text.

import CoreGraphics
import Foundation

enum SkyBackground {

    private typealias RGB = SIMD3<Double>

    /// Accent for the clock and headings: amber near sunrise and sunset, else cyan or purple.
    static func accent(_ weather: Weather?, now: Date) -> CGColor {
        let (day, low) = sun(weather, now: now)
        return low > 0.5 ? Color.orange : day > 0.5 ? Color.cyan : Color.purple
    }

    static func draw(_ ctx: CGContext, _ weather: Weather?, now: Date) {
        let size = CGSize(width: Layout.width, height: Layout.height)
        let (day, low) = sun(weather, now: now)
        let clouds = (weather?.clouds ?? 0) / 100
        let wind = weather?.wind ?? 0
        let wet = weather?.precipitation ?? 0

        // Sky
        var top = mix(RGB(0.02, 0.03, 0.09), RGB(0.02, 0.16, 0.40), day)
        var bottom = mix(RGB(0.05, 0.06, 0.18), RGB(0.05, 0.28, 0.50), day)
        top = mix(top, RGB(0.17, 0.08, 0.30), low * 0.8)
        bottom = mix(bottom, RGB(0.52, 0.20, 0.17), low * 0.8)
        let gray = mix(RGB(0.06, 0.065, 0.085), RGB(0.18, 0.21, 0.25), day)
        top = mix(top, gray * 0.8, clouds * 0.75)
        bottom = mix(bottom, gray * 1.1, clouds * 0.75)
        let dim = 1 - 0.3 * min(wet / 4, 1)
        vertical(ctx, color(top * dim), color(bottom * dim), from: 0, to: size.height)

        guard let weather else { return }

        // Temperature: nothing around 16 °C, full at 0 and 32
        let heat = min(max((weather.temperature - 16) / 16, -1), 1)
        glow(ctx, heat > 0 ? RGB(0.95, 0.38, 0.05) : RGB(0.25, 0.65, 1), alpha: 0.42 * abs(heat),
             center: CGPoint(x: 1500, y: 480), radius: CGSize(width: 1300, height: 480))

        // Clouds, drifting with the wind
        let seconds = now.timeIntervalSinceReferenceDate
        let cloudColor = mix(RGB(0.30, 0.32, 0.42), RGB(0.72, 0.77, 0.85), day)
        for i in 0..<Int((clouds * 9).rounded()) {
            let radius = CGSize(width: 260 + 240 * random(i, 1), height: 60 + 70 * random(i, 2))
            let x = wrap(random(i, 3) * 2900 + seconds * (1 + wind * 0.25), 2900) - 490
            glow(ctx, cloudColor, alpha: 0.20, center: CGPoint(x: x, y: random(i, 4) * 300), radius: radius)
        }

        // Humidity above 60 %: mist rising from the bottom
        let mist = max(weather.humidity - 60, 0) / 40
        vertical(ctx, color(RGB(0.75, 0.82, 0.9), 0), color(RGB(0.75, 0.82, 0.9), 0.20 * mist),
                 from: 180, to: size.height)

        // Wind above 15 km/h: long faint wisps
        ctx.setLineCap(.round)
        for i in 0..<Int(min(max(wind - 15, 0) / 3, 14)) {
            let x = wrap(random(i, 5) * 2500 + seconds * wind, 2500) - 400
            let y = random(i, 6) * 460 + 10, length = 160 + 220 * random(i, 7)
            ctx.setStrokeColor(color(RGB(1, 1, 1), 0.10))
            ctx.setLineWidth(3)
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addCurve(to: CGPoint(x: x + length, y: y - 6),
                         control1: CGPoint(x: x + length * 0.35, y: y - 16),
                         control2: CGPoint(x: x + length * 0.65, y: y + 14))
            ctx.strokePath()
        }

        // Rain and snow. Two frames a second is too slow for falling rain, so the
        // streaks fade in and out in place.
        guard wet > 0 else { return }
        for i in 0..<Int(40 + 140 * min(wet / 6, 1)) {
            let x = random(i, 8) * 1960 - 20, y = random(i, 9) * 500 - 20
            let fade = 0.5 + 0.5 * sin(seconds * 1.3 + Double(i) * 2.4)
            if weather.snowing {
                let r = 2 + 3 * random(i, 10)
                let point = CGPoint(x: wrap(x + seconds * wind * 0.3, 1960), y: wrap(y + seconds * 9, 500) - 10)
                ctx.setFillColor(color(RGB(1, 1, 1), 0.15 + 0.35 * fade))
                ctx.fillEllipse(in: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2))
            } else {
                let length = 22 + 26 * random(i, 10)
                ctx.setStrokeColor(color(RGB(0.65, 0.82, 1), 0.34 * fade))
                ctx.setLineWidth(2)
                ctx.move(to: CGPoint(x: x, y: y))
                ctx.addLine(to: CGPoint(x: x + length * min(wind / 40, 1), y: y + length))
                ctx.strokePath()
            }
        }
    }

    // MARK: - Sun

    /// `day`: 0 at night to 1 in daylight. `low`: 1 at sunrise and sunset, 0 more than 75 minutes away.
    private static func sun(_ weather: Weather?, now: Date) -> (day: Double, low: Double) {
        let midnight = Calendar.current.startOfDay(for: now)
        let rise = now.timeIntervalSince(weather?.sunrise ?? midnight.addingTimeInterval(6.5 * 3600)) / 60
        let set = (weather?.sunset ?? midnight.addingTimeInterval(18.5 * 3600)).timeIntervalSince(now) / 60
        let day = min(max((min(rise, set) + 45) / 90, 0), 1)
        return (day, max(0, 1 - min(abs(rise), abs(set)) / 75))
    }

    // MARK: - Helpers

    private static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a + (b - a) * t }

    private static func color(_ c: RGB, _ alpha: Double = 1) -> CGColor {
        CGColor(red: c.x, green: c.y, blue: c.z, alpha: alpha)
    }

    private static func wrap(_ value: Double, _ limit: Double) -> Double {
        value - (value / limit).rounded(.down) * limit
    }

    /// Same number for the same input, so shapes keep their place between frames.
    private static func random(_ i: Int, _ salt: Int) -> Double {
        wrap(sin(Double(i) * 12.9898 + Double(salt) * 78.233) * 43758.5453, 1)
    }

    private static func vertical(_ ctx: CGContext, _ a: CGColor, _ b: CGColor, from: CGFloat, to: CGFloat) {
        guard let gradient = CGGradient(colorsSpace: nil, colors: [a, b] as CFArray, locations: nil) else { return }
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
    }

    private static func glow(_ ctx: CGContext, _ c: RGB, alpha: Double, center: CGPoint, radius: CGSize) {
        guard alpha > 0.01, let gradient = CGGradient(
            colorsSpace: nil, colors: [color(c, alpha), color(c, 0)] as CFArray, locations: nil) else { return }
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: radius.height / radius.width)
        ctx.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                               endCenter: .zero, endRadius: radius.width, options: [])
        ctx.restoreGState()
    }
}
