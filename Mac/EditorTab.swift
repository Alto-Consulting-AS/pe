import Cocoa

final class TabScrollView: NSScrollView {
  override func scrollWheel(with event: NSEvent) {
    guard let doc = documentView, doc.frame.width > contentSize.width,
      abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
    else {
      super.scrollWheel(with: event)
      return
    }
    let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 32)
    let x = min(doc.frame.width - contentSize.width, max(0, contentView.bounds.minX - delta))
    contentView.scroll(to: NSPoint(x: x, y: 0))
    reflectScrolledClipView(contentView)
  }
}

final class EditorTab: Button {
  static let strip = C(0x3c3f41)
  let close = Button("×") {}
  private var active = false, modified = false
  private var tracking: NSTrackingArea?
  private var hovered = false
  private var icon: NSImage?
  private var tint = ink
  private var markdown = false
  private var scale: CGFloat = 1

  convenience init(_ path: String, in project: Project) {
    self.init(path.name) { [weak project] in project?.openFile(path) }
    toolTip = path
    layer?.cornerRadius = 0
    close.run = { [weak project] in project?.closeTab(path) }
    close.toolTip = "Close " + path.name
    close.setAccessibilityLabel("Close " + path.name)
    close.bg(.clear)
    close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
    close.imagePosition = .imageOnly
    addSubview(close)
    let ext = path.url.pathExtension.lowercased()
    markdown = ["md", "mdx", "markdown"].contains(ext)
    let style = ExplorerIcon.style(path.name, folder: false, expanded: false)
    let plain = ["rs", "txt", "log"].contains(ext) || style.symbol == "doc"
    tint = plain ? C(0xc1c5c9) : style.color
    if !markdown {
      icon = NSImage(
        systemSymbolName: plain
          ? "text.alignleft"
          : style.symbol.replacingOccurrences(of: ".square.fill", with: ".square"),
        accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [tint]))
    }
  }
  func configure(x: CGFloat, zoom: PaneZoom, selected: Bool, dirty: Bool) {
    active = selected
    modified = dirty
    scale = zoom.labelSize / 12
    let face = NSFont.systemFont(ofSize: zoom.labelSize, weight: .medium)
    font = face
    let text = (title as NSString).size(withAttributes: [.font: face]).width
    let w = ceil(min(242 * scale, text + 28 * scale + max(18, 21 * scale) + 3))
    place(x, 0, w, zoom.headerHeight)
    let target = max(18, 21 * scale)
    close.place(w - target - 2, (bounds.height - target) / 2, target, target)
    close.symbolConfiguration = .init(pointSize: max(8, 10 * scale), weight: .medium)
    updateStyle()
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: .zero, options: [.activeInActiveApp, .inVisibleRect, .mouseEnteredAndExited],
      owner: self, userInfo: nil)
    tracking = area
    addTrackingArea(area)
    if let window {
      hovered = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
      updateStyle()
    }
  }
  override func mouseEntered(with event: NSEvent) {
    hovered = true
    updateStyle()
  }
  override func mouseExited(with event: NSEvent) {
    hovered = false
    updateStyle()
  }
  private func updateStyle() {
    bg(active ? C(0x505456) : hovered ? C(0x464a4c) : Self.strip)
    close.isHidden = modified ? !hovered : !active && !hovered
    close.contentTintColor = hovered ? C(0xe2e4e7) : C(0x8b9299)
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    let face = font ?? NSFont.systemFont(ofSize: 12)
    let mid = bounds.midY
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingMiddle
    let attrs: [NSAttributedString.Key: Any] = [
      .font: face, .foregroundColor: active ? C(0xd4d6d8) : C(0xbfc1c4), .paragraphStyle: style,
    ]
    let text = title as NSString
    let h = ceil(text.size(withAttributes: attrs).height)
    let start = 27 * scale
    text.draw(
      in: R(
        x: start, y: floor(mid - h / 2), width: max(0, close.frame.minX - start - 1), height: h + 1),
      withAttributes: attrs)
    if markdown {
      let mark = "M↓" as NSString
      let markAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11 * scale, weight: .heavy), .foregroundColor: C(0x508cf9),
      ]
      mark.draw(
        at: NSPoint(x: 5 * scale, y: mid - mark.size(withAttributes: markAttrs).height / 2),
        withAttributes: markAttrs)
    } else if let icon {
      let sz = icon.size
      let ratio = 17 * scale / max(1, sz.width, sz.height)
      let rect = R(
        x: 15 * scale - sz.width * ratio / 2, y: mid - sz.height * ratio / 2,
        width: sz.width * ratio, height: sz.height * ratio)
      icon.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
      )
    }
    if modified && !hovered {
      accent.setFill()
      NSBezierPath(
        ovalIn: R(
          x: close.frame.midX - 3 * scale, y: mid - 3 * scale, width: 6 * scale, height: 6 * scale)
      ).fill()
    }
    if active {
      (window?.isKeyWindow == true ? C(0x6299df) : C(0x85898e)).setFill()
      R(x: 0, y: isFlipped ? bounds.height - 3 : 0, width: bounds.width, height: 3).fill()
    }
  }
}
