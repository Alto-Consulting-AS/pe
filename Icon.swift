import Cocoa

let dir = "build/Icon.iconset"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let w = n * scale
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: w, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform()
    t.scale(by: CGFloat(w) / 1024)
    t.concat()
    let shape = NSBezierPath(
      roundedRect: NSRect(x: 76, y: 76, width: 872, height: 872), xRadius: 202, yRadius: 202)
    NSGradient(
      starting: NSColor(srgbRed: 0.20, green: 0.26, blue: 0.39, alpha: 1),
      ending: NSColor(srgbRed: 0.06, green: 0.08, blue: 0.13, alpha: 1))!.draw(
        in: shape, angle: -80)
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
    NSGradient(
      starting: NSColor(srgbRed: 0.63, green: 0.91, blue: 1, alpha: 1),
      ending: NSColor(srgbRed: 0.46, green: 0.55, blue: 1, alpha: 1))!.draw(
        in: letters, angle: -55)
    NSColor.white.setFill()
    NSBezierPath(
      roundedRect: NSRect(x: letters.bounds.maxX + 44, y: 196, width: small ? 54 : 34, height: 246),
      xRadius: 16, yRadius: 16
    ).fill()
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "\(dir)/icon_\(n)x\(n)\(scale==2 ? "@2x":"").png"))
  }
}
