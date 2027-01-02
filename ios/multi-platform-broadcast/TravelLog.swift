import CoreLocation
import ImageIO
import SwiftUI

/// the words on a travel log frame, besides its title
struct FrameCaption: Equatable {
    var title = TravelLog.title
    var when: String?
    var place: String?
    var weather: String?

    /// the lines of text: title and date above the photo, place and weather below it.
    /// with nothing to put below there is only the line above, and the strip below stays empty
    var rows: [[String]] {
        let items = [title, when, place, weather].compactMap { $0 }
        return items.count > 2 ? [Array(items.prefix(2)), Array(items.dropFirst(2))] : [items]
    }
}

/// the travel log frame, as the phone draws it: around the live camera, on the send screen, and
/// as the picture that is sent. nothing else draws it: the mac only delivers the picture.
enum TravelLog {
    static let usualTitle = "Leo\u{2019}s Travel Log"
    /// the longest title allowed
    static let titleLimit = 30
    /// the frame's title: the usual one until it is changed on the camera screen, then that, kept across launches
    static var title: String {
        let saved = (UserDefaults.standard.string(forKey: "frameTitle") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return saved.isEmpty ? usualTitle : String(saved.prefix(titleLimit))
    }

    static func when(_ date: Date, zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US")
        format.timeZone = zone
        format.dateFormat = "MMM d, yyyy  h:mm a"
        return format.string(from: date)
    }

    /// the setting in the camera screen's menu: whether the place ends with its state (us) or country
    static let showRegionKey = "showRegion"

    /// the place as the frame words it, with its state or country only if the setting asks for it
    static func worded(_ place: String?, region: String?, shown: Bool = UserDefaults.standard.bool(forKey: showRegionKey)) -> String? {
        guard let place, let region, shown else { return place }
        return place + ", " + region
    }

    /// the place's name, from apple's geocoder: a landmark or district, then the city. the state (us)
    /// or country comes separately, unless there is nothing else to say and it is the name
    static func place(at coordinate: CLLocationCoordinate2D) async -> (name: String, region: String?, zone: TimeZone?)? {
        let marks = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
        guard let mark = marks?.first else { return nil }
        var place = mark.locality ?? mark.subAdministrativeArea ?? mark.name
        if mark.isoCountryCode == "JP", mark.administrativeArea == "Tokyo" { place = "Tokyo" }
        let region = mark.isoCountryCode == "US" ? mark.administrativeArea : mark.country
        let tooBroad: Set<String> = ["Long Island"]
        let landmark = mark.areasOfInterest?.first { !tooBroad.contains($0) }
        var finer = landmark ?? mark.subLocality
        if finer == place { finer = nil }
        let name = [finer, place].compactMap { $0 }.joined(separator: ", ")
        return name.isEmpty ? region.map { ($0, nil, mark.timeZone) } : (name, region, mark.timeZone)
    }

    /// the temperature and sky at that place and hour, from open-meteo
    static func weather(at coordinate: CLLocationCoordinate2D, on date: Date) async -> String? {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        day.timeZone = TimeZone(identifier: "UTC")
        let d = day.string(from: date)
        let fahrenheit = Locale.current.measurementSystem == .us
        // recent days come from the forecast api, older ones from the archive
        let host = date > Date().addingTimeInterval(-80 * 86400) ? "api.open-meteo.com/v1/forecast" : "archive-api.open-meteo.com/v1/archive"
        let address = "https://\(host)?latitude=\(String(format: "%.2f", coordinate.latitude))&longitude=\(String(format: "%.2f", coordinate.longitude))&hourly=temperature_2m,weather_code&start_date=\(d)&end_date=\(d)&timezone=UTC&timeformat=unixtime" + (fahrenheit ? "&temperature_unit=fahrenheit" : "")
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let hourly = json["hourly"] as? [String: Any],
              let times = hourly["time"] as? [Double], let temps = hourly["temperature_2m"] as? [Any], let codes = hourly["weather_code"] as? [Any],
              let i = times.indices.min(by: { abs(times[$0] - date.timeIntervalSince1970) < abs(times[$1] - date.timeIntervalSince1970) }),
              i < temps.count, i < codes.count, let temp = temps[i] as? Double, abs(times[i] - date.timeIntervalSince1970) <= 3600 else { return nil }
        let words = describe((codes[i] as? Int) ?? -1)
        return "\(Int(temp.rounded()))°\(fahrenheit ? "F" : "C")" + (words.isEmpty ? "" : " " + words)
    }

    private static func describe(_ code: Int) -> String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mostly clear"
        case 2: return "Partly cloudy"
        case 3: return "Overcast"
        case 45, 48: return "Fog"
        case 51, 53, 55, 56, 57: return "Drizzle"
        case 61, 80: return "Light rain"
        case 63, 81: return "Rain"
        case 65, 82: return "Heavy rain"
        case 66, 67: return "Freezing rain"
        case 71, 85: return "Light snow"
        case 73: return "Snow"
        case 75, 86: return "Heavy snow"
        case 77: return "Snow grains"
        case 95, 96, 99: return "Thunderstorm"
        default: return ""
        }
    }

    /// the caption for a photo file, read from its own date and location the way the mac reads them
    static func caption(of data: Data) async -> FrameCaption {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return FrameCaption() }
        let exif = (props[kCGImagePropertyExifDictionary] as? [CFString: Any]) ?? [:]
        let gps = (props[kCGImagePropertyGPSDictionary] as? [CFString: Any]) ?? [:]

        var taken: Date?
        var zone: TimeZone?
        if let raw = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String, offset.count >= 6 {
                let sign = offset.hasPrefix("-") ? -1 : 1
                let parts = offset.dropFirst().split(separator: ":").compactMap { Int($0) }
                if parts.count == 2 { zone = TimeZone(secondsFromGMT: sign * (parts[0] * 3600 + parts[1] * 60)) }
            }
            format.timeZone = zone ?? .current
            taken = format.date(from: raw)
        }

        var coordinate: CLLocationCoordinate2D?
        if let lat = gps[kCGImagePropertyGPSLatitude] as? Double, let lng = gps[kCGImagePropertyGPSLongitude] as? Double {
            coordinate = CLLocationCoordinate2D(latitude: (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -lat : lat,
                                                longitude: (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lng : lng)
        }

        var caption = FrameCaption()
        if let coordinate {
            async let found = place(at: coordinate)
            let at = taken
            async let sky: String? = at == nil ? nil : weather(at: coordinate, on: at!)
            if let found = await found {
                caption.place = worded(found.name, region: found.region)
                if zone == nil { zone = found.zone }
            }
            caption.weather = await sky
        }
        if let taken { caption.when = when(taken, zone: zone ?? .current) }
        return caption
    }
}

/// the frame's measurements for a given width: one line above the photo, one below.
/// they depend on the width alone, never on the words: the strip under the photo is kept even
/// while it is empty, so the photo doesn't change size when the place and weather arrive
struct FrameMetrics {
    let width: CGFloat
    let pad: CGFloat          // the black border at the sides: 4.5% of the width
    let photoWidth: CGFloat
    let photoHeight: CGFloat
    let radius: CGFloat       // the photo's corners: 5% of the width
    let inset: CGFloat        // the text is nudged in from the rounded corners
    let size: CGFloat         // text size: the same on every line, whatever the words. a line too long for it is cut short with an ellipsis
    let topBand: CGFloat
    let bottomBand: CGFloat
    var height: CGFloat { topBand + photoHeight + bottomBand }
    /// the line of white just inside the photo's edge: 2pt when the frame fills a 402pt wide screen
    var hairline: CGFloat { photoWidth * 2 / 366 }
    /// how strongly that line is blended in
    static let hairlineStrength: CGFloat = 0.45

    init(width: CGFloat) {
        self.width = width
        pad = width * 0.045
        photoWidth = width - pad * 2
        radius = max(width * 0.05, 1)
        inset = radius * 0.35
        // the text is never made smaller to fit (leo: "dont change size of text just add ellipsis")
        let s = photoWidth * 0.036
        size = s
        // a line of text with room around it: 4.407 and 4.4 text sizes tall
        topBand = s * (1.5 + 1.55 + 0.65 + 0.707)
        bottomBand = s * (1.5 + 1.55 + 0.85 + 0.5)
        // the frame is as tall as chat apps show whole: messages lays a photo out no taller than 3:4
        // and hides the bottom 2.08% of that, so the frame stops there and the photo, the middle of
        // what the camera took, gets all the height the two strips of text leave
        photoHeight = (width * 1.3333 * (1 - 0.0208)).rounded(.down) - topBand - bottomBand
    }

    /// the widest the frame can be drawn inside that space
    static func fitting(_ space: CGSize) -> FrameMetrics {
        let full = FrameMetrics(width: space.width)
        guard full.height > space.height, space.height > 0 else { return full }
        return FrameMetrics(width: (space.width * space.height / full.height).rounded(.down))
    }
}

/// the travel log frame around anything: the live camera, or a photo
struct TravelLogFrame<Photo: View>: View {
    let metrics: FrameMetrics
    let caption: FrameCaption
    /// false when the photo draws the hairline itself (the live camera does)
    var hairline = true
    /// the place or the weather is still being looked for: a soft bar pulses where it will be.
    /// only for the screen: the picture that is sent is drawn without these
    var placeLoading = false
    var weatherLoading = false
    /// given on the camera screen, where tapping the title edits it
    var onTitleTap: (() -> Void)? = nil
    @ViewBuilder var photo: () -> Photo

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: metrics.radius)
        let rows = caption.rows
        VStack(spacing: 0) {
            line(rows[0], titled: true).frame(height: metrics.topBand)
            photo()
                .frame(width: metrics.photoWidth, height: metrics.photoHeight)
                .clipShape(shape)
                // a hairline of white just inside the photo's edge, lightening what is under it
                .overlay { if hairline { shape.strokeBorder(.white.opacity(FrameMetrics.hairlineStrength), lineWidth: metrics.hairline).blendMode(.overlay) } }
            if placeLoading || weatherLoading {
                comingLine.frame(height: metrics.bottomBand)
            } else if rows.count > 1 {
                line(rows[1], titled: false).frame(height: metrics.bottomBand)
            } else {
                Color.clear.frame(height: metrics.bottomBand)
            }
        }
        .frame(width: metrics.width)
        .background(.black)
    }

    /// the line under the photo while some of it is still coming: the place at the left and the
    /// weather at the right, each as its words if they are known and a bar if not
    private var comingLine: some View {
        HStack(spacing: 0) {
            if let place = caption.place { words(place) } else if placeLoading { bar(12).accessibilityLabel("Finding the place") }
            Spacer(minLength: metrics.size * 1.2)
            if let weather = caption.weather { words(weather).fixedSize().layoutPriority(1) } else if weatherLoading { bar(8).accessibilityLabel("Finding the weather") }
        }
        .padding(.horizontal, metrics.pad + metrics.inset)
    }

    /// a bar about that many letters long, fading up and down
    private func bar(_ letters: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: metrics.size * 0.25)
            .fill(.white)
            .frame(width: metrics.size * 0.64 * letters, height: metrics.size * 0.85)
            .phaseAnimator([0.24, 0.1]) { bar, strength in bar.opacity(strength) } animation: { _ in .easeInOut(duration: 0.8) }
    }

    /// words as the frame letters them
    private func words(_ item: String, bright: Bool = false) -> some View {
        Text(item.uppercased())
            .font(.system(size: metrics.size, weight: .medium, design: .monospaced))
            .kerning(metrics.size * 0.04)
            .foregroundStyle(Color(white: bright ? 1 : 0.62))
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// one line, spread edge to edge: the first item flush with the photo's left side, the last with its right.
    /// when the words are too long for the line, the first item (the title, or the place) is cut
    /// short with an ellipsis; the others are always shown whole, a gap away from it
    private func line(_ items: [String], titled: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Spacer(minLength: metrics.size * 1.2) }
                let text = words(item, bright: titled && index == 0)
                    .fixedSize(horizontal: index > 0, vertical: true)
                    .layoutPriority(index > 0 ? 1 : 0)
                if titled, index == 0, let onTitleTap {
                    // the whole height of the strip takes the tap, not just the small letters
                    Button(action: onTitleTap) { text.frame(maxHeight: .infinity).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Edits the title")
                } else {
                    text
                }
            }
            if items.count == 1 { Spacer(minLength: 0) }
        }
        .padding(.horizontal, metrics.pad + metrics.inset)
    }
}
