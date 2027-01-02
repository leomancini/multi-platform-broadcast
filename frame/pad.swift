// pad — adds a strip of spare black under a photo the phone app has already framed, and changes
// nothing else. some chat apps hide the bottom of a photo or lay the message's time over it, and
// the strip keeps the frame's bottom line of text clear of that.
//
//   pad <in> <out.jpg> w|h <share>
//
// the strip is that share of the image's width (w), or of the finished image's height (h).
// the frame itself (title, date, place, weather) is drawn by the phone: ios/.../TravelLog.swift
import AppKit
import ImageIO

func fail(_ m: String) -> Never { FileHandle.standardError.write(("pad: " + m + "\n").data(using: .utf8)!); exit(1) }

let a = CommandLine.arguments
guard a.count == 5 else { fail("usage: pad <in> <out.jpg> w|h <share up to 0.5>") }
guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: a[1]) as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 6000] as CFDictionary) else { fail("can't read \(a[1])") }
guard let share = Double(a[4]).map({ CGFloat($0) }), share >= 0, share <= 0.5, a[3] == "w" || a[3] == "h" else { fail("usage: pad <in> <out.jpg> w|h <share up to 0.5>") }
let w = CGFloat(image.width), h = CGFloat(image.height)
let gap = (a[3] == "w" ? w * share : h * share / (1 - share)).rounded(.up)
let canvas = CGContext(data: nil, width: Int(w), height: Int(h + gap), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
canvas.setFillColor(NSColor.black.cgColor); canvas.fill(CGRect(x: 0, y: 0, width: w, height: h + gap))
canvas.draw(image, in: CGRect(x: 0, y: gap, width: w, height: h))   // origin is bottom-left: the strip is underneath
guard let jpeg = NSBitmapImageRep(cgImage: canvas.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { fail("couldn't encode") }
do { try jpeg.write(to: URL(fileURLWithPath: a[2])) } catch { fail("couldn't write \(a[2])") }
