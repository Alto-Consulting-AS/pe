import Cocoa
import zlib

// Clean non-dithered linear gradient matching NSGradient.draw(in:angle:) projection bounds
func renderLinearGradient(
  width: Int, height: Int, path: CGPath, angleDegrees: CGFloat,
  startColor: (CGFloat, CGFloat, CGFloat), endColor: (CGFloat, CGFloat, CGFloat),
  colorSpace: CGColorSpace
) -> CGImage {
  let radians = angleDegrees * .pi / 180
  var invRot = CGAffineTransform(rotationAngle: -radians)
  let rotBounds = path.copy(using: &invRot)!.boundingBoxOfPath
  let dx = cos(radians)
  let dy = sin(radians)
  let scale = CGFloat(width) / 1024.0
  let minProj = rotBounds.minX * scale
  let maxProj = rotBounds.maxX * scale
  let invSpan = maxProj > minProj ? 1.0 / (maxProj - minProj) : 0.0

  var pixels = [UInt8](repeating: 255, count: width * height * 4)
  let sr = startColor.0, sg = startColor.1, sb = startColor.2
  let dr = endColor.0 - sr, dg = endColor.1 - sg, db = endColor.2 - sb

  for row in 0..<height {
    let py = CGFloat(height - 1 - row) + 0.5
    let yProj = py * dy - minProj
    let rowBase = row * width * 4
    for col in 0..<width {
      let px = CGFloat(col) + 0.5
      var t = (px * dx + yProj) * invSpan
      if t < 0 { t = 0 } else if t > 1 { t = 1 }
      let idx = rowBase + col * 4
      pixels[idx] = UInt8((sr + dr * t) * 255.0 + 0.5)
      pixels[idx + 1] = UInt8((sg + dg * t) * 255.0 + 0.5)
      pixels[idx + 2] = UInt8((sb + db * t) * 255.0 + 0.5)
      pixels[idx + 3] = 255
    }
  }

  let provider = CGDataProvider(data: Data(pixels) as CFData)!
  return CGImage(
    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
    bytesPerRow: width * 4, space: colorSpace,
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

func drawCleanGradient(
  in cg: CGContext, pixelSize: Int, path: NSBezierPath, angle: CGFloat,
  start: (CGFloat, CGFloat, CGFloat), end: (CGFloat, CGFloat, CGFloat),
  colorSpace: CGColorSpace
) {
  let cgPath = path.cgPath
  let img = renderLinearGradient(
    width: pixelSize, height: pixelSize, path: cgPath, angleDegrees: angle,
    startColor: start, endColor: end, colorSpace: colorSpace)
  cg.saveGState()
  cg.addPath(cgPath)
  cg.clip()
  cg.draw(img, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
  cg.restoreGState()
}

func deflateBest(_ raw: [UInt8]) -> Data {
  var destLen = compressBound(uLong(raw.count))
  var outBuf = [UInt8](repeating: 0, count: Int(destLen))
  let rc = raw.withUnsafeBufferPointer { srcPtr in
    outBuf.withUnsafeMutableBufferPointer { dstPtr in
      compress2(dstPtr.baseAddress, &destLen, srcPtr.baseAddress, uLong(raw.count), Z_BEST_COMPRESSION)
    }
  }
  precondition(rc == Z_OK)
  return Data(outBuf[0..<Int(destLen)])
}

@inline(__always)
func paeth(_ a: Int, _ b: Int, _ c: Int) -> Int {
  let p = a + b - c
  let pa = abs(p - a)
  let pb = abs(p - b)
  let pc = abs(p - c)
  if pa <= pb && pa <= pc { return a }
  return pb <= pc ? b : c
}

// Lossless 32-bit RGBA PNG with optimal per-row PNG filter selection and level-9 DEFLATE.
// Avoids indexed-palette PNGs, which macOS IconServices can mis-decode at small sizes in .icns.
func encodeRGBAPNG(rgba: [UInt8], width: Int, height: Int) -> Data {
  let strideBytes = width * 4
  var raw = [UInt8](repeating: 0, count: height * (strideBytes + 1))
  var candidates = [[UInt8]](repeating: [UInt8](repeating: 0, count: strideBytes), count: 5)

  for y in 0..<height {
    let rowOff = y * strideBytes
    let prevOff = (y - 1) * strideBytes
    var bestFilter = 0
    var bestScore = Int.max
    for f in 0..<5 {
      var score = 0
      for x in 0..<strideBytes {
        let cur = Int(rgba[rowOff + x])
        let a = x >= 4 ? Int(rgba[rowOff + x - 4]) : 0
        let b = y > 0 ? Int(rgba[prevOff + x]) : 0
        let c = (x >= 4 && y > 0) ? Int(rgba[prevOff + x - 4]) : 0
        let pred: Int
        switch f {
        case 0: pred = 0
        case 1: pred = a
        case 2: pred = b
        case 3: pred = (a + b) >> 1
        default: pred = paeth(a, b, c)
        }
        let v = UInt8(truncatingIfNeeded: cur - pred)
        candidates[f][x] = v
        score += v < 128 ? Int(v) : 256 - Int(v)
      }
      if score < bestScore {
        bestScore = score
        bestFilter = f
      }
    }
    let dst = y * (strideBytes + 1)
    raw[dst] = UInt8(bestFilter)
    raw.replaceSubrange((dst + 1)..<(dst + 1 + strideBytes), with: candidates[bestFilter])
  }

  var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
  func appendChunk(_ type: String, _ payload: Data) {
    var lenBE = UInt32(payload.count).bigEndian
    png.append(Data(bytes: &lenBE, count: 4))
    var body = Data(type.utf8)
    body.append(payload)
    png.append(body)
    let crc = body.withUnsafeBytes { ptr -> UInt32 in
      UInt32(crc32(0, ptr.bindMemory(to: Bytef.self).baseAddress, uInt(body.count)))
    }
    var crcBE = crc.bigEndian
    png.append(Data(bytes: &crcBE, count: 4))
  }
  var ihdr = Data()
  var wBE = UInt32(width).bigEndian
  var hBE = UInt32(height).bigEndian
  ihdr.append(Data(bytes: &wBE, count: 4))
  ihdr.append(Data(bytes: &hBE, count: 4))
  ihdr.append(contentsOf: [8, 6, 0, 0, 0])  // 8-bit RGBA
  appendChunk("IHDR", ihdr)
  appendChunk("sRGB", Data([0]))
  appendChunk("IDAT", deflateBest(raw))
  appendChunk("IEND", Data())
  return png
}

func renderIconPNG(width w: Int, colorSpace srgb: CGColorSpace) -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: w, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32)!
  NSGraphicsContext.saveGraphicsState()
  let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
  NSGraphicsContext.current = nsCtx
  let t = NSAffineTransform()
  t.scale(by: CGFloat(w) / 1024)
  t.concat()
  let shape = NSBezierPath(
    roundedRect: NSRect(x: 76, y: 76, width: 872, height: 872), xRadius: 202, yRadius: 202)
  drawCleanGradient(
    in: nsCtx.cgContext, pixelSize: w, path: shape, angle: -80,
    start: (0.20, 0.26, 0.39), end: (0.06, 0.08, 0.13), colorSpace: srgb)
  NSColor.white.withAlphaComponent(0.22).setStroke()
  shape.lineWidth = 5
  shape.stroke()
  let small = w <= 32
  let colors = [
    NSColor(srgbRed: 0.55, green: 0.85, blue: 1, alpha: 1),
    NSColor(srgbRed: 0.41, green: 0.65, blue: 1, alpha: 1),
    NSColor(srgbRed: 0.53, green: 0.53, blue: 1, alpha: 1),
  ]
  let start: CGFloat = small ? 224 : 246
  for (i, width) in [1024 - 2 * start, 338, 462].enumerated() {
    colors[i].setFill()
    NSBezierPath(
      roundedRect: NSRect(x: start, y: 730 - 120 * CGFloat(i), width: width, height: small ? 76 : 68),
      xRadius: 27, yRadius: 27
    ).fill()
  }
  let font = NSFont.systemFont(ofSize: small ? 304 : 266, weight: .heavy)
  let letters = NSBezierPath()
  let line = CTLineCreateWithAttributedString(NSAttributedString(string: "PE", attributes: [.font: font]))
  for run in CTLineGetGlyphRuns(line) as! [CTRun] {
    for i in 0..<CTRunGetGlyphCount(run) {
      var glyph = CGGlyph()
      var point = CGPoint.zero
      CTRunGetGlyphs(run, CFRangeMake(i, 1), &glyph)
      CTRunGetPositions(run, CFRangeMake(i, 1), &point)
      letters.move(to: point)
      letters.append(withCGGlyph: glyph, in: font)
    }
  }
  let center = NSAffineTransform()
  center.translateX(by: start - letters.bounds.minX, yBy: 319 - letters.bounds.midY)
  letters.transform(using: center as AffineTransform)
  drawCleanGradient(
    in: nsCtx.cgContext, pixelSize: w, path: letters, angle: -55,
    start: (0.63, 0.91, 1), end: (0.46, 0.55, 1), colorSpace: srgb)
  NSColor.white.setFill()
  NSBezierPath(
    roundedRect: NSRect(x: letters.bounds.maxX + 44, y: 196, width: small ? 54 : 34, height: 246),
    xRadius: 16, yRadius: 16
  ).fill()
  NSGraphicsContext.restoreGraphicsState()

  let count = w * w * 4
  let rawPtr = rep.bitmapData!
  var rgba = [UInt8](repeating: 0, count: count)
  for i in stride(from: 0, to: count, by: 4) {
    let a = Int(rawPtr[i + 3])
    if a == 255 {
      rgba[i] = rawPtr[i]
      rgba[i + 1] = rawPtr[i + 1]
      rgba[i + 2] = rawPtr[i + 2]
      rgba[i + 3] = 255
    } else if a > 0 {
      rgba[i] = UInt8(min(255, (Int(rawPtr[i]) * 255 + a / 2) / a))
      rgba[i + 1] = UInt8(min(255, (Int(rawPtr[i + 1]) * 255 + a / 2) / a))
      rgba[i + 2] = UInt8(min(255, (Int(rawPtr[i + 2]) * 255 + a / 2) / a))
      rgba[i + 3] = UInt8(a)
    }
  }
  return encodeRGBAPNG(rgba: rgba, width: w, height: w)
}

let dir = "build/Icon.iconset"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let specs: [(Int, Int, String)] = [
  (16, 1, "ic04"),
  (16, 2, "ic11"),
  (32, 1, "ic05"),
  (32, 2, "ic12"),
  (128, 1, "ic07"),
  (128, 2, "ic13"),
  (256, 1, "ic08"),
  (256, 2, "ic14"),
  (512, 1, "ic09"),
  (512, 2, "ic10"),
]

var pngCache: [Int: Data] = [:]
var pngByTag: [String: Data] = [:]
for (n, scale, tag) in specs {
  let w = n * scale
  let png = pngCache[w] ?? {
    let data = renderIconPNG(width: w, colorSpace: srgb)
    pngCache[w] = data
    return data
  }()
  try png.write(to: URL(fileURLWithPath: "\(dir)/icon_\(n)x\(n)\(scale == 2 ? "@2x" : "").png"))
  if tag != "ic04" && tag != "ic05" { pngByTag[tag] = png }
}

// Let iconutil generate Apple-native ic04 (16x16 ARGB), ic05 (32x32 ARGB), and info metadata,
// then splice our smaller level-9 RGBA PNGs into the PNG slots (ic11..ic10).
let icnsPath = CommandLine.arguments.dropFirst().first ?? "build/Icon.icns"
let icnsURL = URL(fileURLWithPath: icnsPath)
try? FileManager.default.createDirectory(
  at: icnsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
let rawTmp = icnsURL.deletingLastPathComponent().appendingPathComponent(".iconutil-tmp-\(ProcessInfo.processInfo.processIdentifier).icns")
defer { try? FileManager.default.removeItem(at: rawTmp) }
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", dir, "-o", rawTmp.path]
try tool.run()
tool.waitUntilExit()
precondition(tool.terminationStatus == 0, "iconutil failed")

let native = try Data(contentsOf: rawTmp)
var icnsBody = Data()
var pos = 8
while pos + 8 <= native.count {
  let tag = String(decoding: native[pos..<(pos + 4)], as: UTF8.self)
  let size = native.subdata(in: (pos + 4)..<(pos + 8)).withUnsafeBytes {
    Int(UInt32(bigEndian: $0.load(as: UInt32.self)))
  }
  guard size >= 8, pos + size <= native.count else { break }
  if let compact = pngByTag[tag] {
    icnsBody.append(contentsOf: tag.utf8)
    var chunkSize = UInt32(8 + compact.count).bigEndian
    icnsBody.append(Data(bytes: &chunkSize, count: 4))
    icnsBody.append(compact)
  } else {
    icnsBody.append(native[pos..<(pos + size)])
  }
  pos += size
}

var icns = Data("icns".utf8)
var totalSize = UInt32(8 + icnsBody.count).bigEndian
icns.append(Data(bytes: &totalSize, count: 4))
icns.append(icnsBody)
try icns.write(to: icnsURL)
