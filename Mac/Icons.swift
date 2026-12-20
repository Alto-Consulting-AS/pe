import Cocoa

// Draw crisp template/tinted vector icons directly with CoreGraphics so PE never
// mmaps macOS's 113 MB CoreGlyphs.bundle Assets.car or initializes CoreSVG.
func drawAppIcon(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, tint: C?) -> NSImage {
  let side = max(12, ceil(pointSize * 1.25))
  let size = NSSize(width: side, height: side)
  let image = NSImage(size: size, flipped: false) { rect in
    let color = tint ?? NSColor.white
    color.setStroke()
    color.setFill()
    let s = rect.width
    let lw = max(1.1, s * (weight.rawValue >= NSFont.Weight.semibold.rawValue ? 0.11 : 0.085))

    func stroke(_ build: (NSBezierPath) -> Void) {
      let p = NSBezierPath()
      p.lineWidth = lw
      p.lineCapStyle = .round
      p.lineJoinStyle = .round
      build(p)
      p.stroke()
    }
    func fill(_ p: NSBezierPath) { p.fill() }
    func badge(_ letter: String, filled: Bool) {
      let inset = s * 0.12
      let box = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
      let r = s * 0.18
      let path = NSBezierPath(roundedRect: box, xRadius: r, yRadius: r)
      if filled {
        color.setFill()
        path.fill()
      } else {
        path.lineWidth = lw
        color.setStroke()
        path.stroke()
      }
      let font = uiFont(s * 0.56, .bold)
      let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: filled ? NSColor.white : color,
      ]
      let str = letter as NSString
      let sz = str.size(withAttributes: attrs)
      let pt = NSPoint(x: (s - sz.width) / 2, y: (s - sz.height) / 2)
      if filled, let cg = NSGraphicsContext.current?.cgContext {
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        str.draw(at: pt, withAttributes: attrs)
        cg.restoreGState()
      } else {
        str.draw(at: pt, withAttributes: attrs)
      }
    }
    func glyphText(_ text: String, scale: CGFloat = 0.62, bold: Bool = true) {
      let font = uiFont(s * scale, bold ? .bold : .medium)
      let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
      let str = text as NSString
      let sz = str.size(withAttributes: attrs)
      str.draw(
        at: NSPoint(x: (s - sz.width) / 2, y: (s - sz.height) / 2),
        withAttributes: attrs)
    }

    // Lettered square badges: r.square.fill / r.square, k, t, j, p, g, m
    if name.hasSuffix(".square.fill") || name.hasSuffix(".square") {
      let filled = name.hasSuffix(".fill")
      let ch = String(name.prefix(1)).uppercased()
      badge(ch, filled: filled)
      return true
    }

    switch name {
    case "chevron.right":
      stroke {
        $0.move(to: NSPoint(x: s * 0.36, y: s * 0.22))
        $0.line(to: NSPoint(x: s * 0.66, y: s * 0.50))
        $0.line(to: NSPoint(x: s * 0.36, y: s * 0.78))
      }
    case "chevron.down":
      stroke {
        $0.move(to: NSPoint(x: s * 0.22, y: s * 0.64))
        $0.line(to: NSPoint(x: s * 0.50, y: s * 0.34))
        $0.line(to: NSPoint(x: s * 0.78, y: s * 0.64))
      }
    case "folder", "folder.fill":
      let p = NSBezierPath()
      p.move(to: NSPoint(x: s * 0.12, y: s * 0.22))
      p.line(to: NSPoint(x: s * 0.88, y: s * 0.22))
      p.line(to: NSPoint(x: s * 0.88, y: s * 0.70))
      p.line(to: NSPoint(x: s * 0.48, y: s * 0.70))
      p.line(to: NSPoint(x: s * 0.40, y: s * 0.80))
      p.line(to: NSPoint(x: s * 0.12, y: s * 0.80))
      p.close()
      p.lineJoinStyle = .round
      if name == "folder.fill" {
        fill(p)
      } else {
        p.lineWidth = lw
        p.stroke()
      }
    case "doc", "doc.text":
      let p = NSBezierPath()
      p.move(to: NSPoint(x: s * 0.22, y: s * 0.14))
      p.line(to: NSPoint(x: s * 0.78, y: s * 0.14))
      p.line(to: NSPoint(x: s * 0.78, y: s * 0.64))
      p.line(to: NSPoint(x: s * 0.56, y: s * 0.86))
      p.line(to: NSPoint(x: s * 0.22, y: s * 0.86))
      p.close()
      p.lineWidth = lw
      p.lineJoinStyle = .round
      p.stroke()
      if name == "doc.text" {
        stroke {
          $0.move(to: NSPoint(x: s * 0.34, y: s * 0.52))
          $0.line(to: NSPoint(x: s * 0.66, y: s * 0.52))
          $0.move(to: NSPoint(x: s * 0.34, y: s * 0.34))
          $0.line(to: NSPoint(x: s * 0.62, y: s * 0.34))
        }
      }
    case "text.alignleft":
      stroke {
        $0.move(to: NSPoint(x: s * 0.16, y: s * 0.76))
        $0.line(to: NSPoint(x: s * 0.84, y: s * 0.76))
        $0.move(to: NSPoint(x: s * 0.16, y: s * 0.58))
        $0.line(to: NSPoint(x: s * 0.64, y: s * 0.58))
        $0.move(to: NSPoint(x: s * 0.16, y: s * 0.40))
        $0.line(to: NSPoint(x: s * 0.84, y: s * 0.40))
        $0.move(to: NSPoint(x: s * 0.16, y: s * 0.22))
        $0.line(to: NSPoint(x: s * 0.56, y: s * 0.22))
      }
    case "xmark":
      stroke {
        $0.move(to: NSPoint(x: s * 0.24, y: s * 0.24))
        $0.line(to: NSPoint(x: s * 0.76, y: s * 0.76))
        $0.move(to: NSPoint(x: s * 0.76, y: s * 0.24))
        $0.line(to: NSPoint(x: s * 0.24, y: s * 0.76))
      }
    case "xmark.circle":
      stroke {
        $0.appendOval(in: NSRect(x: s * 0.14, y: s * 0.14, width: s * 0.72, height: s * 0.72))
        $0.move(to: NSPoint(x: s * 0.36, y: s * 0.36))
        $0.line(to: NSPoint(x: s * 0.64, y: s * 0.64))
        $0.move(to: NSPoint(x: s * 0.64, y: s * 0.36))
        $0.line(to: NSPoint(x: s * 0.36, y: s * 0.64))
      }
    case "arrow.down.circle":
      stroke {
        $0.appendOval(in: NSRect(x: s * 0.12, y: s * 0.12, width: s * 0.76, height: s * 0.76))
        $0.move(to: NSPoint(x: s * 0.50, y: s * 0.70))
        $0.line(to: NSPoint(x: s * 0.50, y: s * 0.32))
        $0.move(to: NSPoint(x: s * 0.34, y: s * 0.46))
        $0.line(to: NSPoint(x: s * 0.50, y: s * 0.30))
        $0.line(to: NSPoint(x: s * 0.66, y: s * 0.46))
      }
    case "arrow.clockwise":
      stroke {
        $0.appendArc(
          withCenter: NSPoint(x: s * 0.50, y: s * 0.50), radius: s * 0.32, startAngle: 60,
          endAngle: 350, clockwise: true)
        $0.move(to: NSPoint(x: s * 0.66, y: s * 0.80))
        $0.line(to: NSPoint(x: s * 0.68, y: s * 0.62))
        $0.line(to: NSPoint(x: s * 0.84, y: s * 0.66))
      }
    case "arrow.up.arrow.down":
      stroke {
        $0.move(to: NSPoint(x: s * 0.32, y: s * 0.22))
        $0.line(to: NSPoint(x: s * 0.32, y: s * 0.78))
        $0.move(to: NSPoint(x: s * 0.20, y: s * 0.64))
        $0.line(to: NSPoint(x: s * 0.32, y: s * 0.78))
        $0.line(to: NSPoint(x: s * 0.44, y: s * 0.64))
        $0.move(to: NSPoint(x: s * 0.68, y: s * 0.78))
        $0.line(to: NSPoint(x: s * 0.68, y: s * 0.22))
        $0.move(to: NSPoint(x: s * 0.56, y: s * 0.36))
        $0.line(to: NSPoint(x: s * 0.68, y: s * 0.22))
        $0.line(to: NSPoint(x: s * 0.80, y: s * 0.36))
      }
    case "arrow.up.and.down.text.horizontal":
      stroke {
        $0.move(to: NSPoint(x: s * 0.18, y: s * 0.50))
        $0.line(to: NSPoint(x: s * 0.82, y: s * 0.50))
        $0.move(to: NSPoint(x: s * 0.36, y: s * 0.72))
        $0.line(to: NSPoint(x: s * 0.50, y: s * 0.84))
        $0.line(to: NSPoint(x: s * 0.64, y: s * 0.72))
        $0.move(to: NSPoint(x: s * 0.36, y: s * 0.28))
        $0.line(to: NSPoint(x: s * 0.50, y: s * 0.16))
        $0.line(to: NSPoint(x: s * 0.64, y: s * 0.28))
      }
    case "arrow.down.left":
      stroke {
        $0.move(to: NSPoint(x: s * 0.76, y: s * 0.76))
        $0.line(to: NSPoint(x: s * 0.26, y: s * 0.26))
        $0.move(to: NSPoint(x: s * 0.26, y: s * 0.58))
        $0.line(to: NSPoint(x: s * 0.26, y: s * 0.26))
        $0.line(to: NSPoint(x: s * 0.58, y: s * 0.26))
      }
    case "arrow.up.right":
      stroke {
        $0.move(to: NSPoint(x: s * 0.24, y: s * 0.24))
        $0.line(to: NSPoint(x: s * 0.74, y: s * 0.74))
        $0.move(to: NSPoint(x: s * 0.42, y: s * 0.74))
        $0.line(to: NSPoint(x: s * 0.74, y: s * 0.74))
        $0.line(to: NSPoint(x: s * 0.74, y: s * 0.42))
      }
    case "plus":
      stroke {
        $0.move(to: NSPoint(x: s * 0.50, y: s * 0.20))
        $0.line(to: NSPoint(x: s * 0.50, y: s * 0.80))
        $0.move(to: NSPoint(x: s * 0.20, y: s * 0.50))
        $0.line(to: NSPoint(x: s * 0.80, y: s * 0.50))
      }
    case "arrow.triangle.branch":
      stroke {
        $0.move(to: NSPoint(x: s * 0.28, y: s * 0.16))
        $0.line(to: NSPoint(x: s * 0.28, y: s * 0.70))
        $0.move(to: NSPoint(x: s * 0.28, y: s * 0.34))
        $0.curve(
          to: NSPoint(x: s * 0.70, y: s * 0.62), controlPoint1: NSPoint(x: s * 0.34, y: s * 0.56),
          controlPoint2: NSPoint(x: s * 0.70, y: s * 0.30))
        $0.appendOval(in: NSRect(x: s * 0.18, y: s * 0.70, width: s * 0.20, height: s * 0.20))
        $0.appendOval(in: NSRect(x: s * 0.60, y: s * 0.62, width: s * 0.20, height: s * 0.20))
      }
    case "tag", "tag.fill":
      let p = NSBezierPath()
      p.move(to: NSPoint(x: s * 0.18, y: s * 0.82))
      p.line(to: NSPoint(x: s * 0.50, y: s * 0.82))
      p.line(to: NSPoint(x: s * 0.84, y: s * 0.48))
      p.line(to: NSPoint(x: s * 0.52, y: s * 0.16))
      p.line(to: NSPoint(x: s * 0.18, y: s * 0.50))
      p.close()
      p.lineJoinStyle = .round
      if name == "tag.fill" {
        fill(p)
      } else {
        p.lineWidth = lw
        p.stroke()
      }
    case "slider.horizontal.3":
      stroke {
        for (y, x) in [(0.74, 0.34), (0.50, 0.66), (0.26, 0.44)] as [(CGFloat, CGFloat)] {
          $0.move(to: NSPoint(x: s * 0.16, y: s * y))
          $0.line(to: NSPoint(x: s * 0.84, y: s * y))
          $0.appendOval(
            in: NSRect(x: s * x - s * 0.07, y: s * y - s * 0.07, width: s * 0.14, height: s * 0.14))
        }
      }
    case "swift":
      badge("S", filled: true)
    case "cup.and.saucer.fill":
      badge("J", filled: true)
    case "shippingbox.fill":
      badge("D", filled: true)
    case "curlybraces":
      glyphText("{}", scale: 0.62)
    case "chevron.left.forwardslash.chevron.right":
      glyphText("</>", scale: 0.44)
    case "number":
      glyphText("#", scale: 0.68)
    case "terminal.fill":
      badge(">_", filled: true)
    case "cylinder.fill":
      let top = NSRect(x: s * 0.20, y: s * 0.66, width: s * 0.60, height: s * 0.18)
      let body = NSRect(x: s * 0.20, y: s * 0.24, width: s * 0.60, height: s * 0.50)
      let bot = NSRect(x: s * 0.20, y: s * 0.16, width: s * 0.60, height: s * 0.18)
      fill(NSBezierPath(rect: body))
      fill(NSBezierPath(ovalIn: top))
      fill(NSBezierPath(ovalIn: bot))
    case "photo":
      stroke {
        $0.appendRoundedRect(
          NSRect(x: s * 0.14, y: s * 0.18, width: s * 0.72, height: s * 0.64), xRadius: s * 0.08,
          yRadius: s * 0.08)
        $0.move(to: NSPoint(x: s * 0.20, y: s * 0.26))
        $0.line(to: NSPoint(x: s * 0.44, y: s * 0.52))
        $0.line(to: NSPoint(x: s * 0.60, y: s * 0.36))
        $0.line(to: NSPoint(x: s * 0.72, y: s * 0.48))
        $0.line(to: NSPoint(x: s * 0.82, y: s * 0.26))
      }
    case "lock.fill":
      stroke {
        $0.appendArc(
          withCenter: NSPoint(x: s * 0.50, y: s * 0.56), radius: s * 0.18, startAngle: 0,
          endAngle: 180)
      }
      fill(
        NSBezierPath(
          roundedRect: NSRect(x: s * 0.22, y: s * 0.16, width: s * 0.56, height: s * 0.42),
          xRadius: s * 0.08, yRadius: s * 0.08))
    case "clock":
      stroke {
        $0.appendOval(in: NSRect(x: s * 0.14, y: s * 0.14, width: s * 0.72, height: s * 0.72))
        $0.move(to: NSPoint(x: s * 0.50, y: s * 0.50))
        $0.line(to: NSPoint(x: s * 0.50, y: s * 0.72))
        $0.move(to: NSPoint(x: s * 0.50, y: s * 0.50))
        $0.line(to: NSPoint(x: s * 0.68, y: s * 0.44))
      }
    case "pencil", "square.and.pencil":
      stroke {
        $0.move(to: NSPoint(x: s * 0.22, y: s * 0.22))
        $0.line(to: NSPoint(x: s * 0.74, y: s * 0.74))
        $0.line(to: NSPoint(x: s * 0.82, y: s * 0.66))
        $0.line(to: NSPoint(x: s * 0.30, y: s * 0.14))
        $0.close()
      }
    case "textformat.size":
      glyphText("Aa", scale: 0.58)
    case "macwindow", "app":
      stroke {
        $0.appendRoundedRect(
          NSRect(x: s * 0.14, y: s * 0.18, width: s * 0.72, height: s * 0.64), xRadius: s * 0.10,
          yRadius: s * 0.10)
        $0.move(to: NSPoint(x: s * 0.14, y: s * 0.64))
        $0.line(to: NSPoint(x: s * 0.86, y: s * 0.64))
      }
    case "rectangle.split.2x1":
      stroke {
        $0.appendRoundedRect(
          NSRect(x: s * 0.14, y: s * 0.18, width: s * 0.72, height: s * 0.64), xRadius: s * 0.08,
          yRadius: s * 0.08)
        $0.move(to: NSPoint(x: s * 0.50, y: s * 0.18))
        $0.line(to: NSPoint(x: s * 0.50, y: s * 0.82))
      }
    case "arrow.triangle.turn.up.right.diamond":
      stroke {
        $0.move(to: NSPoint(x: s * 0.50, y: s * 0.12))
        $0.line(to: NSPoint(x: s * 0.88, y: s * 0.50))
        $0.line(to: NSPoint(x: s * 0.50, y: s * 0.88))
        $0.line(to: NSPoint(x: s * 0.12, y: s * 0.50))
        $0.close()
      }
    case "command":
      glyphText("⌘", scale: 0.68, bold: false)
    default:
      stroke {
        $0.appendRoundedRect(
          NSRect(x: s * 0.20, y: s * 0.16, width: s * 0.60, height: s * 0.68), xRadius: s * 0.08,
          yRadius: s * 0.08)
      }
    }
    return true
  }
  image.isTemplate = tint == nil
  return image
}
