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

struct RGBA: Hashable {
  var r, g, b, a: UInt8
}

// Variance-minimizing (Wu/Otsu) palette quantizer in 4D alpha-weighted RGBA space
func quantizeOtsu(_ items: [(RGBA, Int)], limit: Int) -> [RGBA] {
  guard !items.isEmpty, limit > 0 else { return [] }
  if items.count <= limit { return items.map(\.0) }

  struct Bucket {
    var items: [(RGBA, Int)]
    var sse: Double
    var splitChannel: Int
  }

  func makeBucket(_ arr: [(RGBA, Int)]) -> Bucket {
    if arr.count <= 1 { return Bucket(items: arr, sse: 0, splitChannel: 0) }
    var sr = 0.0, sg = 0.0, sb = 0.0, sa = 0.0, tot = 0.0
    for (c, n) in arr {
      let dn = Double(n)
      sr += Double(c.r) * dn; sg += Double(c.g) * dn; sb += Double(c.b) * dn; sa += Double(c.a) * dn
      tot += dn
    }
    let mr = sr / tot, mg = sg / tot, mb = sb / tot, ma = sa / tot
    var vr = 0.0, vg = 0.0, vb = 0.0, va = 0.0
    for (c, n) in arr {
      let dn = Double(n)
      let dr = Double(c.r) - mr, dg = Double(c.g) - mg, db = Double(c.b) - mb, da = Double(c.a) - ma
      vr += dr * dr * dn; vg += dg * dg * dn; vb += db * db * dn; va += da * da * dn * 2.0
    }
    var ch = 0, bestV = vr
    if vg > bestV { bestV = vg; ch = 1 }
    if vb > bestV { bestV = vb; ch = 2 }
    if va > bestV { ch = 3 }
    return Bucket(items: arr, sse: vr + vg + vb + va, splitChannel: ch)
  }

  var buckets = [makeBucket(items)]
  while buckets.count < limit {
    var bestIdx = -1
    var bestSSE = 0.0
    for (i, b) in buckets.enumerated() where b.items.count > 1 && b.sse > bestSSE {
      bestSSE = b.sse
      bestIdx = i
    }
    if bestIdx < 0 { break }
    let b = buckets.remove(at: bestIdx)
    var sorted = b.items
    let ch = b.splitChannel
    sorted.sort {
      switch ch {
      case 0: return ($0.0.r, $0.0.g, $0.0.b, $0.0.a) < ($1.0.r, $1.0.g, $1.0.b, $1.0.a)
      case 1: return ($0.0.g, $0.0.r, $0.0.b, $0.0.a) < ($1.0.g, $1.0.r, $1.0.b, $1.0.a)
      case 2: return ($0.0.b, $0.0.r, $0.0.g, $0.0.a) < ($1.0.b, $1.0.r, $1.0.g, $1.0.a)
      default: return ($0.0.a, $0.0.r, $0.0.g, $0.0.b) < ($1.0.a, $1.0.r, $1.0.g, $1.0.b)
      }
    }
    var totW = 0.0, totR = 0.0, totG = 0.0, totB = 0.0, totA = 0.0
    for (c, n) in sorted {
      let w = Double(n)
      totW += w; totR += Double(c.r) * w; totG += Double(c.g) * w
      totB += Double(c.b) * w; totA += Double(c.a) * w
    }
    var lw = 0.0, lr = 0.0, lg = 0.0, lb = 0.0, la = 0.0
    var bestSplit = 1
    var bestScore = -1.0
    for i in 0..<(sorted.count - 1) {
      let (c, n) = sorted[i]
      let w = Double(n)
      lw += w; lr += Double(c.r) * w; lg += Double(c.g) * w
      lb += Double(c.b) * w; la += Double(c.a) * w
      let rw = totW - lw
      if lw > 0 && rw > 0 {
        let rr = totR - lr, rg = totG - lg, rb = totB - lb, ra = totA - la
        let score = (lr * lr + lg * lg + lb * lb + 2 * la * la) / lw
                  + (rr * rr + rg * rg + rb * rb + 2 * ra * ra) / rw
        if score > bestScore {
          bestScore = score
          bestSplit = i + 1
        }
      }
    }
    buckets.append(makeBucket(Array(sorted[..<bestSplit])))
    buckets.append(makeBucket(Array(sorted[bestSplit...])))
  }

  return buckets.map { b in
    var sr = 0, sg = 0, sb = 0, sa = 0, tot = 0
    for (c, n) in b.items {
      sr += Int(c.r) * n; sg += Int(c.g) * n; sb += Int(c.b) * n; sa += Int(c.a) * n
      tot += n
    }
    return RGBA(
      r: UInt8((sr + tot / 2) / tot),
      g: UInt8((sg + tot / 2) / tot),
      b: UInt8((sb + tot / 2) / tot),
      a: UInt8((sa + tot / 2) / tot))
  }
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

func encodeIndexedPNG(rgba: [UInt8], width: Int, height: Int) -> Data {
  var counts: [RGBA: Int] = [:]
  counts.reserveCapacity(4096)
  for i in stride(from: 0, to: rgba.count, by: 4) {
    let c = RGBA(r: rgba[i], g: rgba[i + 1], b: rgba[i + 2], a: rgba[i + 3])
    counts[c, default: 0] += 1
  }

  var palette: [RGBA] = []
  let transparent = RGBA(r: 0, g: 0, b: 0, a: 0)
  if counts.removeValue(forKey: transparent) != nil {
    palette.append(transparent)
  }
  let semi = counts.filter { $0.key.a < 255 }.map { ($0.key, $0.value) }.sorted {
    ($0.0.a, $0.0.r, $0.0.g, $0.0.b) < ($1.0.a, $1.0.r, $1.0.g, $1.0.b)
  }
  let opaque = counts.filter { $0.key.a == 255 }.map { ($0.key, $0.value) }.sorted {
    ($0.0.r, $0.0.g, $0.0.b) < ($1.0.r, $1.0.g, $1.0.b)
  }

  let remaining = 256 - palette.count
  let semiSlots = min(
    semi.count, max(0, min(48, remaining - min(opaque.count, remaining - min(semi.count, 32)))))
  let opaqueSlots = remaining - semiSlots
  palette.append(contentsOf: quantizeOtsu(semi, limit: semiSlots))
  palette.append(contentsOf: quantizeOtsu(opaque, limit: opaqueSlots))
  palette.sort { ($0.a, $0.r, $0.g, $0.b) < ($1.a, $1.r, $1.g, $1.b) }

  var lookup: [RGBA: UInt8] = [:]
  lookup.reserveCapacity(counts.count + 1)
  func nearest(_ c: RGBA) -> UInt8 {
    if let hit = lookup[c] { return hit }
    var bestIdx = 0
    var bestDist = Int.max
    for (idx, p) in palette.enumerated() {
      let dr = Int(c.r) - Int(p.r)
      let dg = Int(c.g) - Int(p.g)
      let db = Int(c.b) - Int(p.b)
      let da = Int(c.a) - Int(p.a)
      let d = dr * dr + dg * dg + db * db + 2 * da * da
      if d < bestDist {
        bestDist = d
        bestIdx = idx
        if d == 0 { break }
      }
    }
    let u = UInt8(bestIdx)
    lookup[c] = u
    return u
  }

  var raw = [UInt8](repeating: 0, count: height * (width + 1))
  for y in 0..<height {
    let dstRow = y * (width + 1)
    raw[dstRow] = 0
    let srcRow = y * width * 4
    for x in 0..<width {
      let off = srcRow + x * 4
      raw[dstRow + 1 + x] = nearest(
        RGBA(r: rgba[off], g: rgba[off + 1], b: rgba[off + 2], a: rgba[off + 3]))
    }
  }

  var plte = Data(capacity: palette.count * 3)
  var trns = Data()
  var lastNonOpaque = -1
  for (i, p) in palette.enumerated() {
    plte.append(contentsOf: [p.r, p.g, p.b])
    if p.a < 255 { lastNonOpaque = i }
  }
  if lastNonOpaque >= 0 {
    for i in 0...lastNonOpaque { trns.append(palette[i].a) }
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
  ihdr.append(contentsOf: [8, 3, 0, 0, 0])  // 8-bit indexed palette
  appendChunk("IHDR", ihdr)
  appendChunk("sRGB", Data([0]))
  appendChunk("PLTE", plte)
  if !trns.isEmpty { appendChunk("tRNS", trns) }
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
  return encodeIndexedPNG(rgba: rgba, width: w, height: w)
}

let dir = "build/Icon.iconset"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let specs: [(Int, Int, String)] = [
  (16, 1, "icp4"),
  (16, 2, "ic11"),
  (32, 1, "icp5"),
  (32, 2, "ic12"),
  (128, 1, "ic07"),
  (128, 2, "ic13"),
  (256, 1, "ic08"),
  (256, 2, "ic14"),
  (512, 1, "ic09"),
  (512, 2, "ic10"),
]

var pngCache: [Int: Data] = [:]
var icnsBody = Data()
for (n, scale, tag) in specs {
  let w = n * scale
  let png = pngCache[w] ?? {
    let data = renderIconPNG(width: w, colorSpace: srgb)
    pngCache[w] = data
    return data
  }()
  try png.write(to: URL(fileURLWithPath: "\(dir)/icon_\(n)x\(n)\(scale == 2 ? "@2x" : "").png"))
  icnsBody.append(contentsOf: tag.utf8)
  var chunkSize = UInt32(8 + png.count).bigEndian
  icnsBody.append(Data(bytes: &chunkSize, count: 4))
  icnsBody.append(png)
}

let icnsPath = CommandLine.arguments.dropFirst().first ?? "build/Icon.icns"
let icnsURL = URL(fileURLWithPath: icnsPath)
try? FileManager.default.createDirectory(
  at: icnsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
var icns = Data("icns".utf8)
var totalSize = UInt32(8 + icnsBody.count).bigEndian
icns.append(Data(bytes: &totalSize, count: 4))
icns.append(icnsBody)
try icns.write(to: icnsURL)
