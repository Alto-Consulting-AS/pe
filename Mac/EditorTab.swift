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
  private static let activeBg = C(0x505456)
  private static let hoverBg = C(0x464a4c)
  private static let hoverCloseTint = C(0xe2e4e7)
  private static let normalCloseTint = C(0x8b9299)
  private static let activeTitleColor = C(0xd4d6d8)
  private static let inactiveTitleColor = C(0xbfc1c4)
  private static let markdownColor = C(0x508cf9)
  private static let keyIndicatorColor = C(0x6299df)
  private static let inactiveIndicatorColor = C(0x85898e)
  private static let plainTint = C(0xc1c5c9)
  private static let truncatingStyle: NSMutableParagraphStyle = {
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingMiddle
    return style
  }()
  let close = Button("×") {}
  private var active = false, modified = false
  private var tracking: NSTrackingArea?
  private var hovered = false
  private var icon: NSImage?
  private var tint = ink
  private var markdown = false
  private var scale: CGFloat = 1
  private var titleAttrs: [NSAttributedString.Key: Any] = [:]
  private var titleHeight: CGFloat = 15
  private var markAttrs: [NSAttributedString.Key: Any] = [:]
  private var markHeight: CGFloat = 13

  convenience init(_ path: String, in project: Project) {
    self.init(path.name) { [weak project] in project?.openFile(path) }
    toolTip = path
    layer?.cornerRadius = 0
    close.run = { [weak project] in project?.closeTab(path) }
    close.toolTip = "Close " + path.name
    close.setAccessibilityLabel("Close " + path.name)
    close.bg(srgbClear)
    close.image = symbolImage("xmark", pointSize: 10, weight: .medium)
    close.imagePosition = .imageOnly
    addSubview(close)
    let ext = path.ns.pathExtension.lowercased()
    markdown = ["md", "mdx", "markdown"].contains(ext)
    let style = ExplorerIcon.style(path.name, folder: false, expanded: false)
    let plain = ["rs", "txt", "log"].contains(ext) || style.symbol == "doc"
    tint = plain ? Self.plainTint : style.color
    if !markdown {
      let sym =
        plain
        ? "text.alignleft"
        : style.symbol.replacingOccurrences(of: ".square.fill", with: ".square")
      icon = symbolImage(sym, pointSize: 13, weight: .regular, tint: tint)
    }
  }
  func configure(x: CGFloat, zoom: PaneZoom, selected: Bool, dirty: Bool) {
    active = selected
    modified = dirty
    scale = zoom.labelSize / 12
    let face = uiFont(zoom.labelSize, .medium)
    font = face
    let textSize = (title as NSString).size(withAttributes: [.font: face])
    titleHeight = ceil(textSize.height)
    let w = ceil(min(242 * scale, textSize.width + 28 * scale + max(18, 21 * scale) + 3))
    place(x, 0, w, zoom.headerHeight)
    let target = max(18, 21 * scale)
    close.place(w - target - 2, (bounds.height - target) / 2, target, target)
    close.image = symbolImage("xmark", pointSize: max(8, 10 * scale), weight: .medium)
    if markdown {
      let markFont = uiFont(11 * scale, .heavy)
      markAttrs = [.font: markFont, .foregroundColor: Self.markdownColor]
      markHeight = ("M↓" as NSString).size(withAttributes: markAttrs).height
    }
    updateStyle()
  }
  func setDirty(_ dirty: Bool) {
    guard modified != dirty else { return }
    modified = dirty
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
    bg(active ? Self.activeBg : hovered ? Self.hoverBg : Self.strip)
    close.isHidden = modified ? !hovered : !active && !hovered
    close.contentTintColor = hovered ? Self.hoverCloseTint : Self.normalCloseTint
    let face = font ?? uiFont(12)
    titleAttrs = [
      .font: face,
      .foregroundColor: active ? Self.activeTitleColor : Self.inactiveTitleColor,
      .paragraphStyle: Self.truncatingStyle,
    ]
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    let mid = bounds.midY
    let text = title as NSString
    let start = 27 * scale
    text.draw(
      in: R(
        x: start, y: floor(mid - titleHeight / 2), width: max(0, close.frame.minX - start - 1),
        height: titleHeight + 1),
      withAttributes: titleAttrs)
    if markdown {
      ("M↓" as NSString).draw(
        at: NSPoint(x: 5 * scale, y: mid - markHeight / 2),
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
      (window?.isKeyWindow == true ? Self.keyIndicatorColor : Self.inactiveIndicatorColor).setFill()
      R(x: 0, y: isFlipped ? bounds.height - 3 : 0, width: bounds.width, height: 3).fill()
    }
  }
}
