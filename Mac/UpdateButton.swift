import Cocoa

/// The entire right end of the tab strip is clickable, even outside the small pill.
final class UpdateButton: Button {
  private(set) var spinner: CAShapeLayer?
  private static let mint = C(0xa1e6cc)
  private static let normal = C(0x294e48)
  private static let pressed = C(0x1f403b)
  private static let outline = C(0x43756a)

  func configure(progress: String?) -> CGFloat {
    if let progress, spinner != nil, toolTip == progress { return 108 }
    if progress == nil, let spinner {
      spinner.removeFromSuperlayer()
      self.spinner = nil
    }
    let text = progress.map { $0.last == "…" ? String($0.dropLast()) : $0 } ?? "Update"
    if title != text {
      title = text
      isEnabled = progress == nil
      toolTip = progress ?? "Download the update and restart PE"
      setAccessibilityLabel(progress ?? "Update and restart PE")
      needsLayout = true
      needsDisplay = true
    }
    if progress != nil && spinner == nil {
      let indicator = CAShapeLayer()
      indicator.bounds = R(x: 0, y: 0, width: 14, height: 14)
      indicator.path = CGPath(ellipseIn: indicator.bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)
      indicator.fillColor = nil
      indicator.strokeColor = Self.mint.cgColor
      indicator.strokeEnd = 0.75
      indicator.lineWidth = 2
      indicator.lineCap = .round
      layer?.addSublayer(indicator)
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.toValue = -2 * Double.pi
        rotation.duration = 1
        rotation.repeatCount = .infinity
        indicator.add(rotation, forKey: "spin")
      }
      spinner = indicator
      needsLayout = true
    }
    return progress == nil ? 90 : 108
  }

  private var caption: NSAttributedString {
    NSAttributedString(string: title, attributes: [
      .font: uiFont(11, .medium),
      .foregroundColor: isEnabled ? Self.mint : C(0xd3d9de),
    ])
  }

  override func layout() {
    super.layout()
    spinner?.position = NSPoint(x: floor(bounds.midX - (caption.size().width + 19) / 2) + 7,
                                y: floor(bounds.midY))
  }

  override func draw(_ dirtyRect: NSRect) {
    EditorTab.strip.setFill()
    bounds.fill()
    let text = caption
    let size = text.size()
    let x = floor(bounds.midX - (size.width + 19) / 2)
    if isEnabled {
      let height = min(22, bounds.height - 4)
      let pill = NSBezierPath(roundedRect: R(x: 6.5, y: floor(bounds.midY - height / 2) + 0.5,
        width: bounds.width - 13, height: height - 1), xRadius: 11, yRadius: 11)
      (isHighlighted ? Self.pressed : Self.normal).setFill()
      pill.fill()
      Self.outline.setStroke()
      pill.stroke()
      let y = floor(bounds.midY)
      let arrow = NSBezierPath(ovalIn: R(x: x, y: y - 7, width: 14, height: 14))
      arrow.move(to: NSPoint(x: x + 7, y: y - 3.5))
      arrow.line(to: NSPoint(x: x + 7, y: y + 3))
      arrow.move(to: NSPoint(x: x + 4, y: y))
      arrow.line(to: NSPoint(x: x + 7, y: y + 3))
      arrow.line(to: NSPoint(x: x + 10, y: y))
      arrow.lineWidth = 1.4
      arrow.lineCapStyle = .round
      Self.mint.setStroke()
      arrow.stroke()
    }
    text.draw(at: NSPoint(x: x + 19, y: floor(bounds.midY - size.height / 2)))
  }
}
