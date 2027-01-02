// travel-log — the frame every outgoing photo gets: the photo as a rounded rectangle on black,
// with white text spread edge to edge, by default one line above it and one below:
//
//   Leo's Travel Log                         <date & time>
//   [ photo ]
//   <city>                        <weather then and there>
//
//   travel-log <in> <out.jpg> [both|below|above|two-below]
//
// date, time and place come from the photo's own exif data. the city is looked up with apple's
// geocoder and the weather with open-meteo (coordinates rounded to about a kilometre first).
import AppKit
import CoreLocation
import ImageIO

// the title is "Leo's Travel Log" unless TRAVEL_LOG_TITLE says otherwise: the phone app lets its
// owner change it. one short line, never more than 30 characters
let title: String = {
  let given = (ProcessInfo.processInfo.environment["TRAVEL_LOG_TITLE"] ?? "")
    .components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespaces)
  return given.isEmpty ? "Leo\u{2019}s Travel Log" : String(given.prefix(30))
}()
func fail(_ m: String) -> Never { FileHandle.standardError.write(("travel-log: " + m + "\n").data(using: .utf8)!); exit(1) }
func note(_ m: String) { FileHandle.standardError.write((m + "\n").data(using: .utf8)!) }

let a = CommandLine.arguments
// travel-log --pad <in> <out.jpg> w|h <share>
// for a photo the phone has already framed: adds the strip of spare black some chat apps need
// under it and changes nothing else. the strip is that share of the image's width (w), or of the
// finished image's height (h)
if a.count == 6, a[1] == "--pad" {
  guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: a[2]) as CFURL, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 6000] as CFDictionary) else { fail("can't read \(a[2])") }
  guard let share = Double(a[5]).map({ CGFloat($0) }), share >= 0, share <= 0.5, a[4] == "w" || a[4] == "h" else { fail("usage: travel-log --pad <in> <out.jpg> w|h <share up to 0.5>") }
  let w = CGFloat(image.width), h = CGFloat(image.height)
  let gap = (a[4] == "w" ? w * share : h * share / (1 - share)).rounded(.up)
  let canvas = CGContext(data: nil, width: Int(w), height: Int(h + gap), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  canvas.setFillColor(NSColor.black.cgColor); canvas.fill(CGRect(x: 0, y: 0, width: w, height: h + gap))
  canvas.draw(image, in: CGRect(x: 0, y: gap, width: w, height: h))   // origin is bottom-left: the strip is underneath
  guard let jpeg = NSBitmapImageRep(cgImage: canvas.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { fail("couldn't encode") }
  do { try jpeg.write(to: URL(fileURLWithPath: a[3])) } catch { fail("couldn't write \(a[3])") }
  exit(0)
}
guard a.count >= 3 && a.count <= 6 else { fail("usage: travel-log <in> <out.jpg> [both|below|above|two-below] [tallest height/width] [hidden bottom share]") }
guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: a[1]) as CFURL, nil) else { fail("can't read \(a[1])") }
let thumbOpts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2400]
guard var photo = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { fail("not an image") }

// ---- exif: when and where ----
let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
let exif = (props[kCGImagePropertyExifDictionary] as? [CFString: Any]) ?? [:]
let gps = (props[kCGImagePropertyGPSDictionary] as? [CFString: Any]) ?? [:]

var taken: Date?            // the instant
var zone: TimeZone?         // the camera's zone at the time
if let raw = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
  let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
  if let off = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String, off.count >= 6 {
    let sign: Int = off.hasPrefix("-") ? -1 : 1
    let p = off.dropFirst().split(separator: ":").compactMap { Int($0) }
    if p.count == 2 { zone = TimeZone(secondsFromGMT: sign * (p[0] * 3600 + p[1] * 60)) }
  }
  f.timeZone = zone ?? .current
  taken = f.date(from: raw)
}

var coord: CLLocationCoordinate2D?
if let lat = gps[kCGImagePropertyGPSLatitude] as? Double, let lng = gps[kCGImagePropertyGPSLongitude] as? Double {
  let la = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -lat : lat
  let lo = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lng : lng
  coord = CLLocationCoordinate2D(latitude: la, longitude: lo)
}

// ---- city from the coordinates ----
var city: String?
if let c = coord {
  var done = false
  CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)) { marks, _ in
    if let m = marks?.first {
      // most specific name, then the recognisable city, then the state (us only). the country is only named when nothing nearer is known.
      var place = m.locality ?? m.subAdministrativeArea ?? m.name
      // tokyo's wards come back as the "city" (Ota, Meguro); the name people know is the region
      if m.isoCountryCode == "JP", m.administrativeArea == "Tokyo" { place = "Tokyo" }
      let region = m.isoCountryCode == "US" ? m.administrativeArea : nil
      // a named place (airport, park, landmark) beats the district, unless it is a broad area
      // that is less specific than the district. never the street or building number.
      let tooBroad: Set<String> = ["Long Island"]
      let landmark = m.areasOfInterest?.first { !tooBroad.contains($0) }
      var finer = landmark ?? m.subLocality
      if finer == place { finer = nil }
      city = [finer, place, region].compactMap { $0 }.joined(separator: ", ")
      if city?.isEmpty ?? true { city = m.country }
      // the place's named zone gives a proper abbreviation (EST) where the exif offset only gives GMT-5
      if let named = m.timeZone, zone == nil || named.secondsFromGMT(for: taken ?? Date()) == zone!.secondsFromGMT() { zone = named }
    }
    done = true
  }
  let deadline = Date().addingTimeInterval(10)
  while !done && Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
}

// ---- weather at that place and hour ----
func describe(_ code: Int) -> String {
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
var weather: String?
if let c = coord, let t = taken {
  let day = DateFormatter(); day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"; day.timeZone = TimeZone(identifier: "UTC")
  let d = day.string(from: t)
  let fahrenheit = Locale.current.measurementSystem == .us
  // recent days come from the forecast api, older ones from the archive
  let host = t > Date().addingTimeInterval(-80 * 86400) ? "api.open-meteo.com/v1/forecast" : "archive-api.open-meteo.com/v1/archive"
  let url = "https://\(host)?latitude=\(String(format: "%.2f", c.latitude))&longitude=\(String(format: "%.2f", c.longitude))&hourly=temperature_2m,weather_code&start_date=\(d)&end_date=\(d)&timezone=UTC&timeformat=unixtime" + (fahrenheit ? "&temperature_unit=fahrenheit" : "")
  var done = false
  URLSession.shared.dataTask(with: URL(string: url)!) { data, _, _ in
    defer { done = true }
    guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let hourly = json["hourly"] as? [String: Any],
          let times = hourly["time"] as? [Double], let temps = hourly["temperature_2m"] as? [Any], let codes = hourly["weather_code"] as? [Any] else { return }
    guard let i = times.indices.min(by: { abs(times[$0] - t.timeIntervalSince1970) < abs(times[$1] - t.timeIntervalSince1970) }),
          let temp = temps[i] as? Double, abs(times[i] - t.timeIntervalSince1970) <= 3600 else { return }
    let words = describe((codes[i] as? Int) ?? -1)
    weather = "\(Int(temp.rounded()))°\(fahrenheit ? "F" : "C")" + (words.isEmpty ? "" : " " + words)
  }.resume()
  let deadline = Date().addingTimeInterval(12)
  while !done && Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
}

var when: String?
if let t = taken {
  let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.timeZone = zone ?? .current; f.dateFormat = "MMM d, yyyy  h:mm a"
  when = f.string(from: t)
}
let items = [title, when, city, weather].compactMap { $0 }
note("when: \(when ?? "missing")  |  city: \(city ?? "missing")  |  weather: \(weather ?? "missing")")

// ---- draw ----
// layout: "both" (default) = one line above the photo and one below; "below" / "above" = a single
// line holding everything; "two-below" = two lines under the photo
let layout = a.count > 3 ? a[3] : "both"
guard ["both", "below", "above", "two-below"].contains(layout) else { fail("layout must be both, below, above or two-below") }
// optional 4th argument: the tallest the finished image may be, as height / width (1.3333 for the
// 3:4 bubble messages shows). a photo that would make it taller is cropped, top and bottom evenly.
// 0 means no limit.
let tallest: CGFloat? = a.count > 4 ? Double(a[4]).flatMap { $0 > 0 ? CGFloat($0) : nil } : nil
// the frame is always as tall as chat apps show whole (see standardHeight below), and the photo
// is the middle of the picture, cropped to fill it; the phone's camera shows the same crop
// (ios/multi-platform-broadcast/TravelLog.swift). a photo wider than that shape is narrowed here
// to a little taller than it ever needs to be (the strips of text decide exactly how tall), and
// the height is trimmed to fit further down
do {
  let width = (Double(photo.height) / 1.25).rounded(.down)
  if Double(photo.width) > width, let narrowed = photo.cropping(to: CGRect(x: ((Double(photo.width) - width) / 2).rounded(), y: 0, width: width, height: Double(photo.height))) { photo = narrowed }
}
let pw = CGFloat(photo.width)
var ph = CGFloat(photo.height)
// the photo's corners are made concentric with the rounded corners the chat app gives the whole
// image: inner radius = outer radius - side border. the outer radius is what messages on ios uses,
// measured from a screenshot: about 7.1% of the bubble's width. the strips above and below the
// photo are taller than the side border, to give the text room (leo: keep that gap, crop the photo).
let uniform = false
let concentric = layout == "both"
let outerRadiusShare: CGFloat = 0.0707
let border = (pw / (1 - 0.09) * 0.045).rounded()         // 4.5% of the finished width
let pad = concentric ? border : (min(pw, ph) * 0.045).rounded()   // black border on the sides, and on any edge without text
// leo asked for rounder corners than the concentric ones (which came to about 2.6% of the width):
// 5% of the finished width. ios/multi-platform-broadcast/TravelLog.swift draws the same frame on
// the phone and has to use the same figure
let photoRadiusShare: CGFloat = 0.05
let radius = concentric ? max((pw + pad * 2) * photoRadiusShare, 4) : min(pw, ph) * 0.045
let inset = radius * 0.35                                // nudge the text in from the rounded corners
let lineW = pw - inset * 2

let split = (layout == "both" || layout == "two-below") && items.count > 2
let rows: [[String]] = split ? [Array(items.prefix(2)), Array(items.dropFirst(2))] : [items]
var topRows: [Int] = [], bottomRows: [Int] = []
switch layout {
case "above": topRows = Array(rows.indices)
case "both": topRows = [0]; bottomRows = Array(rows.indices.dropFirst())
default: bottomRows = Array(rows.indices)
}

func strings(_ row: [String], _ s: CGFloat, boldFirst: Bool) -> [NSAttributedString] {
  row.enumerated().map { i, t in
    NSAttributedString(string: t.uppercased(), attributes: [.font: NSFont.monospacedSystemFont(ofSize: s, weight: .medium), .foregroundColor: (boldFirst && i == 0) ? NSColor.white : NSColor(white: 0.62, alpha: 1), .kern: s * 0.04])
  }
}
// every line uses the same size, whatever the words: the text is never made smaller to fit
// (leo: "dont change size of text just add ellipsis"). the phone's copy uses the same sizes
var size = (pw * (split ? 0.036 : 0.034)).rounded()
if uniform { size = min(size, (pad * 0.62).rounded()) }  // the text has to sit inside the border
// a line too long for its width has its first item (the title, or the place) cut short with an
// ellipsis; the others are always shown whole
func width(_ row: [String], _ r: Int) -> CGFloat {
  strings(row, size, boldFirst: r == 0).reduce(0) { $0 + $1.size().width } + size * 1.2 * CGFloat(row.count - 1)
}
let shown: [[String]] = rows.enumerated().map { r, row in
  var row = row
  guard var first = row.first else { return row }
  while width(row, r) > lineW && first.count > 1 {
    first.removeLast()
    row[0] = first.trimmingCharacters(in: .whitespaces) + "…"
  }
  return row
}

let lineH = (size * 1.55).rounded()
let outerTop = (size * 0.65).rounded()                    // extra room between the top text and the top edge
let outerBottom = (size * 0.85).rounded()                 // and between the bottom text and the bottom edge
let innerTop = (size * 0.707).rounded()                   // extra room between the top text and the photo
let innerBottom = (size * 0.5).rounded()                  // and between the photo and the bottom text
func band(_ n: Int, _ outer: CGFloat, _ inner: CGFloat) -> CGFloat { (n == 0 || uniform) ? pad : (size * 1.5 + lineH * CGFloat(n) + outer + inner).rounded() }   // a text strip, or plain border
let topBand = band(topRows.count, outerTop, innerTop), bottomBand = band(bottomRows.count, outerBottom, innerBottom)
let W = pw + pad * 2
// optional 5th argument: the share of the finished height that the chat app hides at the bottom.
// messages on ios lays a photo out at 3:4 and then covers the bottom 7pt of it (measured from
// screenshots: 21px of 1011), so that much spare black goes under the bottom strip. whatsapp
// lays its "hd" badge and the message's time over the bottom of a photo, so it gets a gap too;
// with no height limit the gap is that share of whatever the finished height comes to.
let hiddenShare: CGFloat = a.count > 5 ? min(max(CGFloat(Double(a[5]) ?? 0), 0), 0.5) : 0
let hidden = tallest.map { (W * $0 * hiddenShare).rounded(.up) }
  ?? ((topBand + ph + bottomBand) * hiddenShare / (1 - hiddenShare)).rounded(.up)
// messages shows a photo no taller than 3:4 and hides the bottom 2.08% of that; the frame is
// exactly that tall, and the photo is trimmed top and bottom to make it so. the gap an app
// needs (messages, whatsapp) is added underneath, which changes the image's height, not the photo
let standardHeight = (W * 1.3333 * (1 - 0.0208)).rounded(.down)
if topBand + ph + bottomBand > standardHeight {
  let keep = standardHeight - topBand - bottomBand
  if let cropped = photo.cropping(to: CGRect(x: 0, y: ((ph - keep) / 2).rounded(), width: pw, height: keep)) { photo = cropped; ph = keep }
}
let H = topBand + ph + bottomBand + hidden
let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

let frame = CGRect(x: pad, y: bottomBand + hidden, width: pw, height: ph)          // origin is bottom-left
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.clip()
ctx.interpolationQuality = .high
ctx.draw(photo, in: frame)
// inner edge highlight: a hairline of white just inside the photo's edge, overlay-blended so it
// lightens what is under it. drawn as a stroke twice the width, with the outer half clipped away.
// 2pt on the phone's screen, where the frame is 402pt wide and the photo 366pt (leo: "2px"):
// 0.546% of the photo's width, about 11px on a 2000px wide photo. the phone's copy uses the same share
let hairline = max(1, (pw * 2 / 366).rounded())
ctx.setBlendMode(.overlay)
ctx.setStrokeColor(NSColor(white: 1, alpha: 0.45).cgColor)   // at full strength it read as a solid white line (leo: less intense); the phone's copy matches
ctx.setLineWidth(hairline * 2)
ctx.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
ctx.strokePath()
ctx.setBlendMode(.normal)
ctx.restoreGState()

// each line is justified: first item flush with the photo's left edge, last flush with its right edge
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
func draw(_ which: [Int], stripTop: CGFloat) {
  for (n, r) in which.enumerated() {
    let drawn = strings(shown[r], size, boldFirst: r == 0)
    let total = drawn.reduce(0) { $0 + $1.size().width }
    let gap = drawn.count > 1 ? (lineW - total) / CGFloat(drawn.count - 1) : 0
    var x = pad + inset
    let box = uniform ? stripTop - pad + (pad - lineH) / 2 : stripTop - size * 0.75 - lineH * CGFloat(n + 1)
    for s in drawn {
      s.draw(at: CGPoint(x: x, y: box + (lineH - s.size().height) / 2))
      x += s.size().width + gap
    }
  }
}
// one line in a strip, centred by eye: the capital letters' height (all the text is capitals) sits
// in the exact middle of the strip, ignoring the empty room fonts leave for descenders
func drawCentred(_ r: Int, stripBottom: CGFloat, stripHeight: CGFloat) {
  let font = NSFont.monospacedSystemFont(ofSize: size, weight: .medium)
  let drawn = strings(shown[r], size, boldFirst: r == 0)
  let total = drawn.reduce(0) { $0 + $1.size().width }
  let gap = drawn.count > 1 ? (lineW - total) / CGFloat(drawn.count - 1) : 0
  let baseline = stripBottom + (stripHeight - font.capHeight) / 2
  var x = pad + inset
  for s in drawn {
    s.draw(at: CGPoint(x: x, y: (baseline + font.descender).rounded()))
    x += s.size().width + gap
  }
}
if tallest == nil && layout == "both" && topRows.count <= 1 && bottomRows.count <= 1 {
  // everywhere but messages: the strips are shown whole, so the text goes in their middle
  // (above any gap left for what the chat app lays over the bottom)
  if let r = topRows.first { drawCentred(r, stripBottom: H - topBand, stripHeight: topBand) }
  if let r = bottomRows.first { drawCentred(r, stripBottom: hidden, stripHeight: bottomBand) }
} else {
  // messages: gaps tuned by hand against its bubble, which hides part of the bottom strip
  draw(topRows, stripTop: H - (topRows.isEmpty ? 0 : outerTop))
  draw(bottomRows, stripTop: bottomBand + hidden - (bottomRows.isEmpty ? 0 : innerBottom))
}
NSGraphicsContext.current = nil
note("layout \(layout), text size \(Int(size))px on a \(Int(W))px wide image")

guard let data = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else { fail("couldn't encode") }
do { try data.write(to: URL(fileURLWithPath: a[2])) } catch { fail("couldn't write \(a[2])") }
