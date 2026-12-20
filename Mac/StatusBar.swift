import Cocoa

private let statusInk = C(0xbfc1c4)
private let statusFace = uiFont(13, .regular)
private let statusTruncatingStyle: NSMutableParagraphStyle = {
  let style = NSMutableParagraphStyle()
  style.lineBreakMode = .byTruncatingMiddle
  return style
}()
private let statusAttrs: [NSAttributedString.Key: Any] = [
  .font: statusFace, .foregroundColor: statusInk,
]
private let statusClippedAttrs: [NSAttributedString.Key: Any] = [
  .font: statusFace, .foregroundColor: statusInk, .paragraphStyle: statusTruncatingStyle,
]
private let statusBranchIcon: NSImage = NSImage(
  size: NSSize(width: 19, height: 16), flipped: false
) { _ in
  statusInk.setStroke()
  let p = NSBezierPath()
  p.lineWidth = 1.3
  p.move(to: NSPoint(x: 4, y: 1))
  p.line(to: NSPoint(x: 4, y: 11))
  p.move(to: NSPoint(x: 4, y: 4))
  p.curve(
    to: NSPoint(x: 12, y: 9), controlPoint1: NSPoint(x: 5, y: 8),
    controlPoint2: NSPoint(x: 12, y: 3))
  p.appendOval(in: R(x: 2, y: 11, width: 4, height: 4))
  p.appendOval(in: R(x: 10, y: 9, width: 4, height: 4))
  p.stroke()
  return true
}

// The path changes on file switches, not on each caret movement.
final class BreadcrumbButton: Button {
  private(set) var parts = [String]()
  private var widths = [CGFloat]()
  private var fileIcon: NSImage?
  private var current: String?
  private(set) var pathWidth: CGFloat = 0

  func update(root: String, path: String) {
    guard current != path else { return }
    current = path
    let relative = path.rel(root)
    parts = path.hasPrefix(root + "/") || path.isEmpty ? [root.name] : []
    parts += relative.split(separator: "/").map(String.init)
    widths = parts.map { ceil(($0 as NSString).size(withAttributes: statusAttrs).width) }
    fileIcon = nil
    if !path.isEmpty {
      let symbol = ExplorerIcon.style(path.name, folder: false, expanded: false).symbol
      let plain =
        symbol == "doc" || ["rs", "log", "txt"].contains(path.ns.pathExtension.lowercased())
      fileIcon = symbolImage(
        plain ? "text.alignleft" : symbol, pointSize: 13, weight: .regular, tint: statusInk)
    }
    pathWidth =
      widths.reduce(0, +) + CGFloat(max(0, parts.count - 1)) * 24 + (fileIcon == nil ? 0 : 21)
    let full = path.isEmpty ? root : path
    setAccessibilityLabel("Toggle sidebar, " + full)
    toolTip = full + "\nToggle sidebar"
    needsDisplay = true
  }

  override func draw(_ rect: NSRect) {
    guard let last = parts.indices.last else { return }
    let y = floor((bounds.height - statusFace.ascender + statusFace.descender) / 2)
    var x: CGFloat = 0
    func separator() {
      let stroke = NSBezierPath()
      let mid = bounds.midY
      stroke.move(to: NSPoint(x: x + 10, y: mid - 4))
      stroke.line(to: NSPoint(x: x + 14, y: mid))
      stroke.line(to: NSPoint(x: x + 10, y: mid + 4))
      stroke.lineWidth = 1.35
      statusInk.setStroke()
      stroke.stroke()
      x += 24
    }
    func text(_ name: String, _ width: CGFloat) {
      let available = max(0, bounds.width - x)
      if width <= available {
        name.draw(at: NSPoint(x: x, y: y), withAttributes: statusAttrs)
      } else {
        name.draw(in: R(x: x, y: y, width: available, height: 18), withAttributes: statusClippedAttrs)
      }
      x += width
    }
    let leaf = widths[last] + (fileIcon == nil ? 0 : 21)
    var first = 0
    if pathWidth > bounds.width && last > 0 {
      first = last
      var available = bounds.width - leaf - 38
      if last > 1 && available >= widths[0] + 24 {
        text(parts[0], widths[0])
        separator()
        available -= widths[0] + 24
      }
      if available >= 0 {
        text("…", 14)
        separator()
        while first > 1 && available >= widths[first - 1] + 24 {
          first -= 1
          available -= widths[first] + 24
        }
      }
    }
    for i in first...last {
      if i != first { separator() }
      if i == last, let icon = fileIcon, bounds.width - x > 42 {
        icon.draw(
          in: R(x: x, y: bounds.midY - 7, width: 14, height: 14),
          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        x += 21
      }
      text(parts[i], widths[i])
    }
  }
}

extension Project {
  func setupStatus() {
    statusBar.fillColor = EditorTab.strip
    statusBar.add(show, footer, position, encoding, git)
    show.run = { [weak self] in self?.toggleTree() }
    show.isBordered = false
    show.target = show
    show.action = #selector(Button.go)
    show.focusRingType = .none
    for field in [footer, position, encoding] {
      field.font = statusFace
      field.textColor = statusInk
    }
    position.alignment = .right
    position.toolTip = "Line and column"
    encoding.toolTip = "File encoding"
    git.bg(srgbClear)
    git.font = statusFace
    git.contentTintColor = statusInk
    git.imagePosition = .imageLeading
    git.cell?.lineBreakMode = .byTruncatingMiddle
    git.image = statusBranchIcon
    git.isHidden = true
  }

  func setBranch(_ name: String) {
    let title = name.isEmpty ? "HEAD" : name
    guard git.title != title || git.isHidden else { return }
    git.title = title
    git.toolTip = title + "\nSearch branches and Git actions"
    git.isHidden = false
    layoutStatus()
  }

  func layoutStatus() {
    let width = view.bounds.width
    statusBar.place(0, 0, width, 30)
    var end = width - 14
    if !git.isHidden {
      let size = min(large ? 132 : width * 0.28, ceil(git.intrinsicContentSize.width) + 4)
      end -= size
      git.place(end, 2, size, 26)
      end -= 16
    }
    encoding.isHidden = path.isEmpty
    position.isHidden = path.isEmpty
    if !path.isEmpty {
      end -= 44
      encoding.place(end, 6, 44, 18)
      end -= 16
      let space: CGFloat = large ? 105 : 98
      position.place(end - space, 6, space, 18)
      end -= space + 12
    }
    if large {
      ensureLargeViews()
      pageSummary.isHidden = false
      slider.isHidden = false
      tail.isHidden = false
      tail.title = following ? "✓ Follow" : "Follow"
      tail.place(end - 76, 3, 76, 24)
      end -= 86
      let span = min(140, width * 0.12)
      slider.place(end - span, 5, span, 20)
      end -= span + 10
      pageSummary.place(end - 148, 6, 148, 17)
      end -= 160
    } else if largeViewsLoaded {
      pageSummary.isHidden = true
      slider.isHidden = true
      tail.isHidden = true
    }
    show.update(root: root, path: path)
    show.place(14, 0, min(show.pathWidth + 2, end - 14), 30)
    footer.place(14, 6, end - 14, 18)
  }

  func statusMessage(_ text: String) {
    footer.stringValue = text
    footer.toolTip = text.isEmpty ? nil : text
    footer.isHidden = text.isEmpty
    show.isHidden = !text.isEmpty
  }
}
