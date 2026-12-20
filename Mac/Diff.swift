import Cocoa

final class Graph: NSView {
  private static let colors = [accent, C(0xc895ec), green, C(0xe9ae68), red]
  var row = Row()
  override func draw(_ r: R) {
    let x: (Int) -> CGFloat = { 9 + CGFloat($0) * 12 }
    for e in row.rows(7) {
      let path = NSBezierPath()
      path.move(to: NSPoint(x: x(e.num(0)), y: bounds.height))
      path.line(to: NSPoint(x: x(e.num(0)), y: bounds.midY))
      path.line(to: NSPoint(x: x(e.num(1)), y: 0))
      Self.colors[e.num(0) % 5].setStroke()
      path.lineWidth = 1.3
      path.stroke()
    }
    let lane = row.num(6)
    Self.colors[lane % 5].setFill()
    NSBezierPath(ovalIn: R(x: x(lane) - 4, y: bounds.midY - 4, width: 8, height: 8)).fill()
  }
}

private final class CommitCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("CommitCell")
  let g = Graph()
  let title = label("", ink)
  let ref = label("", green)
  let who = label("")
  let date = label("")
  private var listFontSize: CGFloat = 12
  private var listHeight: CGFloat = 24
  private var graphWidth: CGFloat = 24
  private var hasRef = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.reuseID
    add(g, title, ref, who, date)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(_ r: Row, zoom: PaneZoom) {
    listFontSize = zoom.labelSize
    listHeight = zoom.rowHeight
    let font = uiFont(listFontSize)
    title.stringValue = r.str(2)
    ref.stringValue = r.str(5)
    who.stringValue = r.str(3)
    date.stringValue = r.str(4)
    for field in [title, ref, who, date] { field.font = font }
    g.row = r
    g.needsDisplay = true
    graphWidth = min(100, CGFloat(max(r.num(6), r.rows(7).count) + 1) * 12 + 12)
    hasRef = !ref.stringValue.isEmpty
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let w = bounds.width > 0 ? bounds.width : 400
    g.place(0, 0, graphWidth, listHeight)
    let rw: CGFloat = hasRef ? min(140, w * 0.2) : 0
    let info: CGFloat = w > 530 * listFontSize / 12 ? 220 * listFontSize / 12 : 0
    title.place(graphWidth, 3, w - graphWidth - info - rw - 8, listHeight - 6)
    ref.place(w - info - rw, 3, rw, listHeight - 6)
    who.place(w - info, 3, info * 0.55, listHeight - 6)
    date.place(w - info * 0.41, 3, info * 0.41, listHeight - 6)
  }
}

func commitCell(in table: NSTableView, row: Row, zoom: PaneZoom) -> NSView {
  let cell =
    (table.makeView(withIdentifier: CommitCell.reuseID, owner: nil) as? CommitCell)
    ?? CommitCell(frame: .zero)
  cell.configure(row, zoom: zoom)
  return cell
}

func commitView(_ r: Row, zoom: PaneZoom) -> NSView {
  let cell = CommitCell(frame: .zero)
  cell.configure(r, zoom: zoom)
  return cell
}

final class MapStrip: NSView {
  private static let colors = [base, green, red, accent]
  var kinds = [UInt8]()
  weak var connectors: Connectors?
  var jump: ((Int) -> Void)?
  override func mouseDown(with event: NSEvent) {
    jump?(
      Int((1 - convert(event.locationInWindow, from: nil).y / bounds.height) * CGFloat(kinds.count))
    )
  }
  override func draw(_ r: R) {
    guard let connectors, !kinds.isEmpty else { return }
    let step = bounds.height / CGFloat(kinds.count)
    for run in connectors.runs {
      Self.colors[run.kind].setFill()
      if step <= 3 {
        // Adjacent marks overlap. Draw their union once for the whole run.
        R(x: 1, y: bounds.height - CGFloat(run.end) * step, width: 5,
          height: 3 + CGFloat(run.end - run.start - 1) * step).fill()
      } else {
        for i in run.start..<run.end {
          R(x: 1, y: bounds.height - CGFloat(i + 1) * step, width: 5, height: 3).fill()
        }
      }
    }
  }
}
final class Difference: NSObject, NSWindowDelegate {
  let win = makeWindow("Diff", 1210, 810), view = Surface(), lhs = Code.make(false, role: .diff),
    rhs = Code.make(false, role: .diff), status = label(), a = label(), b = label(),
    position = label("", ink), strip = MapStrip(),
    connectors = Connectors()
  let layoutID: String
  let root: String, files: [String], left: String, right: String
  var index: Int, changes = [Int](), current = -1, boundary = 0, generation = 0,
    observations = [NSObjectProtocol](), syncing = false
  var onClose: (() -> Void)?
  var file: String { files[index] }
  var last = "", fromEnd = false
  let ignore = NSButton(checkboxWithTitle: "Ignore whitespace", target: nil, action: nil),
    fold = NSButton(checkboxWithTitle: "Collapse unchanged", target: nil, action: nil)
  init(_ root: String, _ paths: [String], _ i: Int, _ old: String, _ new: String, frame: NSRect, ownerID: String? = nil) {
    layoutID = "diff." + (ownerID ?? root)
    self.root = root
    files = paths
    index = i
    left = old
    right = new
    super.init()
    app.layouts.restore(win, id: layoutID, fallback: frame)
    win.contentView = view
    win.delegate = self
    view.fillColor = chrome
    let prev = Button("↑  ⇧F7") { [weak self] in self?.step(-1) }
    let next = Button("↓  F7") { [weak self] in self?.step(1) }
    for c in [ignore, fold] {
      c.target = self
      c.action = #selector(options)
      c.font = uiFont(12)
    }
    lhs.1.isLeft = true
    strip.connectors = connectors
    connectors.left = lhs.1
    connectors.right = rhs.1
    position.alignment = .right
    position.font = mono(12)
    for v in [lhs.1, rhs.1] {
      v.focusChanged = { [weak self, weak v] in
        if let v { self?.showPosition(v) }
      }
      observations.append(
        NotificationCenter.default.addObserver(
          forName: NSTextView.didChangeSelectionNotification, object: v, queue: .main
        ) { [weak self, weak v] _ in
          guard let s = self, let v, !s.syncing, s.win.firstResponder === v else { return }
          if v.body.length > 0 && v.selectedRange().location == v.body.length {
            v.setSelectedRange(NSRange(location: v.body.length - 1, length: 0))
            return
          }
          v.preferredColumn = nil
          s.showPosition(v)
        })
    }
    view.add(connectors)
    view.add(lhs.0, rhs.0, position, status, a, b, prev, next, ignore, fold, strip)
    view.resize = { [weak self] in
      guard let s = self else { return }
      let w = s.view.bounds.width
      let h = s.view.bounds.height
      let center = ceil(max(92, s.lhs.1.textSize * 9.2))
      let m = floor((w - center - 8) / 2)
      prev.place(8, h - 33, 62, 28)
      next.place(72, h - 33, 58, 28)
      s.ignore.place(146, h - 32, 150, 26)
      s.fold.place(298, h - 32, 168, 26)
      s.status.place(470, h - 27, w - 480, 18)
      s.a.place(14, h - 58, m - 20, 20)
      s.b.place(m + center + 12, h - 58, m - 165, 20)
      s.position.place(w - 160, h - 58, 146, 20)
      s.lhs.0.place(0, 0, m, h - 62)
      s.connectors.place(m, 0, center, h - 62)
      s.rhs.0.place(m + center, 0, w - m - center - 8, h - 62)
      s.strip.place(w - 8, 0, 8, h - 62)
    }
    for (from, to) in [(lhs.0, rhs.0), (rhs.0, lhs.0)] {
      observations.append(
        NotificationCenter.default.addObserver(
          forName: NSView.boundsDidChangeNotification, object: from.contentView, queue: .main
        ) { [weak self] _ in
          guard let s = self, !s.syncing else { return }
          s.syncing = true
          let source = from === s.lhs.0 ? s.lhs.1 : s.rhs.1
          let target = from === s.lhs.0 ? s.rhs.1 : s.lhs.1
          var point = from.contentView.bounds.origin
          let height = source.diffHeight
          let center = from.contentView.bounds.midY - source.textContainerOrigin.y
          let line = min(source.mapping.count, max(0, Int(center / height)))
          let row = source.mapping.row(line)
          let other = target.mapping.line(row)
          if target.mapping.line(row + 1) == other && line < source.mapping.count {
            // Keep the opposite pane still while crossing a one-sided change.
            point.y =
              CGFloat(other) * height + target.textContainerOrigin.y - to.contentSize.height / 2
          } else {
            point.y += CGFloat(other - line) * height
          }
          point.y = min(max(0, point.y), max(0, target.bounds.height - to.contentSize.height))
          point.x = min(max(0, point.x), max(0, target.bounds.width - to.contentSize.width))
          to.contentView.scroll(to: point)
          to.reflectScrolledClipView(to.contentView)
          s.syncing = false
          s.connectors.needsDisplay = true
        })
    }
    strip.jump = { [weak self] n in self?.go(n) }
  }
  func present() {
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(rhs.1)
    refresh()
  }
  private var moving = false
  func windowWillMove(_ notification: Notification) { moving = true }
  func windowDidEndLiveResize(_ notification: Notification) {
    app.layouts.save(win, id: layoutID)
  }
  func windowDidMove(_ notification: Notification) {
    if moving && !win.inLiveResize {
      moving = false
      app.layouts.schedule(win, id: layoutID)
    }
  }
  func windowWillClose(_ notification: Notification) {
    for o in observations { NotificationCenter.default.removeObserver(o) }
    observations.removeAll()
    generation += 1
    strip.kinds = []
    connectors.runs = []
    changes = []
    // AppKit may retain the closed window until the next event loop.
    // Detach the large documents as soon as their observers are gone.
    win.makeFirstResponder(nil)
    for (scroll, pane) in [lhs, rhs] {
      pane.textStorage?.delegate = nil
      if let observer = pane.observer { NotificationCenter.default.removeObserver(observer) }
      pane.observer = nil
      scroll.documentView = nil
      pane.mapping = DiffLines()
      pane.numbers = DiffNumbers()
      pane.bands = []
      pane.load("", colorizeNow: false)
    }
    onClose?()
    DispatchQueue.main.async { reclaimMemory() }
  }
  @objc func options() { refresh() }
  func poll() { if right == "local" && stamp(root + "/" + file) != last { refresh(true) } }
  func refresh(_ preserve: Bool = false) {
    generation += 1
    let token = generation
    last = stamp(root + "/" + file)
    boundary = 0
    let pos = rhs.0.contentView.bounds.origin
    let selections = [lhs.1.selectedRange(), rhs.1.selectedRange()]
    win.title = "\(file)   ·   \(index+1) of \(files.count)"
    a.stringValue = "▣  \(left.isEmpty ? "Empty":String(left.prefix(10)))    \(file)"
    b.stringValue = "▣  " + (right == "local" ? "Working tree" : String(right.prefix(10)))
    a.textColor = ink
    b.textColor = ink
    status.stringValue = "Comparing…"
    work(
      "diff",
      [
        "p": root, "file": file, "left": left, "rev": right, "ignore": ignore.state == .on,
        "fold": fold.state == .on,
      ]
    ) { [weak self] r in
      guard let s = self, s.generation == token else { return }
      let runs = r.row.rows(0)
      s.changes = r.row.indices.contains(1) ? r.row[1] as? [Int] ?? [] : []
      s.strip.kinds = runs.flatMap { repeatElement(UInt8($0.num(0)), count: $0.num(1)) }
      s.strip.needsDisplay = true
      s.syncing = true
      s.connectors.configure(runs: runs)
      for (side, v) in [s.lhs.1, s.rhs.1].enumerated() {
        v.file = s.file
        v.loadComparison(
          r.row.indices.contains(side + 2) ? r.row[side + 2] as? Row ?? [] : [], runs,
          s.strip.kinds, colorizeNow: false
        )
        if preserve {
          let old = selections[side]
          let start = min(old.location, v.body.length)
          v.setSelectedRange(
            NSRange(location: start, length: min(old.length, v.body.length - start)))
        }
      }
      s.syncing = false
      s.showPosition(s.active)
      if !r.error.isEmpty {
        s.status.stringValue = r.error
        s.status.toolTip = r.error
        return
      }
      s.current = s.changes.isEmpty ? -1 : (preserve ? min(s.current, s.changes.count - 1) : 0)
      if preserve {
        s.rhs.0.contentView.scroll(to: pos)
        s.lhs.1.colorize()
        s.rhs.1.colorize()
      } else if let first = s.fromEnd ? s.changes.last : s.changes.first {
        s.go(first)
      } else {
        s.lhs.1.colorize()
        s.rhs.1.colorize()
      }
      s.fromEnd = false
      s.describe()
    }
  }
  var active: Code { win.firstResponder === lhs.1 ? lhs.1 : rhs.1 }
  func showPosition(_ v: Code) {
    v.needsDisplay = true
    connectors.needsDisplay = true
    let i = v.caretLine
    guard v.numbers.indices.contains(i), v.numbers[i] > 0 else {
      position.stringValue = ""
      return
    }
    let col =
      v.body.substring(
        with: NSRange(location: v.starts[i], length: v.selectedRange().location - v.starts[i])
      ).count + 1
    position.stringValue = "Ln \(v.numbers[i])  Col \(col)"
  }
  func describe() {
    status.stringValue =
      changes.isEmpty ? "No differences" : "Change \(current+1) of \(changes.count)"
  }
  func go(_ n: Int) {
    syncing = true
    for v in [lhs.1, rhs.1] {
      let i = min(v.mapping.line(n), max(0, v.numbers.count - 1))
      v.preferredColumn = nil
      v.jump(i)
      v.centerSelectionInVisibleArea(nil)
    }
    syncing = false
    if strip.kinds.indices.contains(n) {
      if strip.kinds[n] == 2 { win.makeFirstResponder(lhs.1) }
      if strip.kinds[n] == 1 { win.makeFirstResponder(rhs.1) }
    }
    showPosition(active)
    current = changes.lastIndex(where: { $0 <= n }) ?? -1
    describe()
  }
  func step(_ d: Int) {
    let j = current + d
    if changes.indices.contains(j) {
      boundary = 0
      go(changes[j])
      return
    }
    guard files.indices.contains(index + d) else {
      status.stringValue = d > 0 ? "End of review" : "Start of review"
      return
    }
    if boundary != d {
      boundary = d
      status.stringValue = d > 0 ? "F7 again for next file" : "⇧F7 again for previous file"
      return
    }
    fromEnd = d < 0
    index += d
    refresh()
  }
  func handle(_ k: String) -> Bool {
    switch k {
    case "@f", "@g", "$@g":
      let v = win.firstResponder === rhs.1 ? rhs.1 : lhs.1
      let item = NSMenuItem()
      item.tag =
        (k == "@f"
        ? NSTextFinder.Action.showFindInterface : k == "@g" ? .nextMatch : .previousMatch).rawValue
      v.performTextFinderAction(item)
    case "up", "down", "left", "right":
      guard win.firstResponder === active else { return false }
      switch k {
      case "up": active.moveDiffLine(-1)
      case "down": active.moveDiffLine(1)
      case "left": active.moveLeft(nil)
      default: active.moveRight(nil)
      }
      active.scrollRangeToVisible(active.selectedRange())
    case "esc", "@w": win.close()
    case "f7": step(1)
    case "$f7": step(-1)
    case "^$tab":
      let other = active === lhs.1 ? rhs.1 : lhs.1
      let row = active.mapping.row(active.caretLine)
      let i = min(other.mapping.line(row), max(0, other.numbers.count - 1))
      other.jump(i)
      win.makeFirstResponder(other)
    default: return false
    }
    return true
  }
}
