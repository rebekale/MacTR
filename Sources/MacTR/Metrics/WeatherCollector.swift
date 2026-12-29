// WeatherCollector.swift — Current weather outside, from Open-Meteo and NOAA radar
//
// Open-Meteo needs no key. WeatherKit would need a provisioning profile, which a
// plain `swift build` does not have. The place is a setting: run outside an .app
// bundle, MacTR did not show up in Location Services. It is rounded to 0.01°
// (about 1 km) before it is sent: 0.1° was enough to land on a hill 200 m higher.
//
// Open-Meteo is a forecast model and misses small showers, so rain also comes from
// NOAA radar (US only).

import CoreGraphics
import Foundation
import ImageIO

struct Weather: Sendable {
    var temperature: Double  // °C
    var humidity: Double     // 0...100
    var precipitation: Double  // mm per hour
    var snowing: Bool
    var clouds: Double       // 0...100
    var wind: Double         // km/h
    var sunrise: Date
    var sunset: Date
    var fetched = Date()
}

final class WeatherCollector: @unchecked Sendable {

    /// "latitude,longitude"
    static let placeKey = "weatherPlace"

    private let lock = NSLock()
    private var _weather: Weather?
    private var timer: DispatchSourceTimer?
    private var lastProblem = ""

    /// Nil until the first reading, and again when the last one is over 2 hours old.
    var weather: Weather? {
        lock.withLock { _weather.flatMap { $0.fetched.timeIntervalSinceNow > -7200 ? $0 : nil } }
    }

    /// Safe to call on every frame.
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now(), repeating: 60)
        t.setEventHandler { [weak self] in self?.update() }
        t.resume()
        timer = t
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        timer?.cancel()
        timer = nil
    }

    // MARK: - Private

    /// Every 5 minutes, or every minute while there is no reading (no network after login).
    private func update() {
        if let age = weather?.fetched.timeIntervalSinceNow, age > -300 { return }
        let place = (UserDefaults.standard.string(forKey: Self.placeKey) ?? "")
            .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard place.count == 2 else { return report("No place set (\(Self.placeKey))") }
        Task {
            do {
                async let radar = Self.radarRain(latitude: place[0], longitude: place[1])
                var weather = try await Self.fetch(latitude: place[0], longitude: place[1])
                let rain = try? await radar
                if let rain, rain > weather.precipitation {
                    weather.precipitation = rain
                    weather.snowing = weather.snowing || weather.temperature < 1
                }
                self.lock.withLock { [weather] in self._weather = weather }
                self.report((weather.precipitation > 0 ? "OK, rain or snow" : "OK, dry")
                    + (rain == nil ? ", no radar" : ""))
            } catch {
                self.report("\(error.localizedDescription)")
            }
        }
    }

    private static func fetch(latitude: Double, longitude: Double) async throws -> Weather {
        struct Reply: Decodable {
            struct Current: Decodable {
                let interval, temperature_2m, relative_humidity_2m, precipitation, snowfall: Double
                let cloud_cover, wind_speed_10m: Double
            }
            struct Daily: Decodable { let sunrise, sunset: [Double] }
            let current: Current
            let daily: Daily
        }
        let place = String(format: "latitude=%.2f&longitude=%.2f", latitude, longitude)
        guard let url = URL(string: "https://api.open-meteo.com/v1/forecast?\(place)"
            + "&current=temperature_2m,relative_humidity_2m,precipitation,snowfall,cloud_cover,wind_speed_10m"
            + "&daily=sunrise,sunset&forecast_days=1&timezone=auto&timeformat=unixtime")
        else { throw URLError(.badURL) }
        let reply = try JSONDecoder().decode(Reply.self, from: try await download(url))
        guard let sunrise = reply.daily.sunrise.first, let sunset = reply.daily.sunset.first,
              reply.current.interval > 0 else { throw URLError(.cannotParseResponse) }
        let now = reply.current
        return Weather(temperature: now.temperature_2m, humidity: now.relative_humidity_2m,
                       precipitation: now.precipitation * 3600 / now.interval, snowing: now.snowfall > 0,
                       clouds: now.cloud_cover, wind: now.wind_speed_10m,
                       sunrise: Date(timeIntervalSince1970: sunrise),
                       sunset: Date(timeIntervalSince1970: sunset))
    }

    /// Strongest radar echo within about 4 km, as a rough mm per hour. 0 when dry.
    private static func radarRain(latitude: Double, longitude: Double) async throws -> Double {
        let layer = "conus_bref_qcd", size = 9
        let box = String(format: "%.2f,%.2f,%.2f,%.2f", longitude - 0.04, latitude - 0.04,
                         longitude + 0.04, latitude + 0.04)
        guard let url = URL(string: "https://opengeo.ncep.noaa.gov/geoserver/conus/\(layer)/ows"
            + "?service=WMS&version=1.1.1&request=GetMap&layers=\(layer)&styles=&srs=EPSG:4326"
            + "&bbox=\(box)&width=\(size)&height=\(size)&format=image/png&transparent=true")
        else { throw URLError(.badURL) }
        guard let source = CGImageSourceCreateWithData(try await download(url) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw URLError(.cannotDecodeContentData) }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let data = ctx.data else { throw URLError(.cannotDecodeContentData) }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var strongest = 0.0
        for i in stride(from: 0, to: size * size * 4, by: 4) where bytes[i + 3] >= 128 {
            strongest = max(strongest, rain(red: Int(bytes[i]), green: Int(bytes[i + 1]), blue: Int(bytes[i + 2])))
        }
        return strongest
    }

    /// Radar map colors: gray-blue (too weak to reach the ground), light blue, green, then
    /// yellow to red.
    private static func rain(red: Int, green: Int, blue: Int) -> Double {
        if red > 150 { return 8 }
        if green > blue + 40 { return 2 }
        return green >= 140 ? 0.5 : 0
    }

    private static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("weather-client", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private func report(_ message: String) {
        let isNew = lock.withLock { () -> Bool in
            defer { lastProblem = message }
            return lastProblem != message
        }
        if isNew { log("[Weather] \(message)") }
    }
}
