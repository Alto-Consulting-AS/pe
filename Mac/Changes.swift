import Cocoa

final class ChangeNode {
  let name: String, path: String, status: String, key: String
  var children = [String: ChangeNode]()
  var total = 0, checked = 0
  init(_ name: String, _ path: String, _ status: String, _ group: String) {
    self.name = name
    self.path = path
    self.status = status
    key = group + "/" + path
  }
  var folder: Bool { status.isEmpty }
  func add(_ path: String, status: String, checked: Bool = false) {
    var parent = self
    let parts = path.split(separator: "/")
    var prefix = ""
    for (i, part) in parts.enumerated() {
      parent.total += 1
      if checked { parent.checked += 1 }
      let name = String(part)
      prefix += (i == 0 ? "" : "/") + name
      let leaf = i == parts.count - 1
      // A commit can replace a file with a directory at the same path.
      let childKey = leaf ? name : name + "/"
      if parent.children[childKey] == nil {
        parent.children[childKey] = ChangeNode(name, prefix, leaf ? status : "", self.name)
      }
      parent = parent.children[childKey]!
    }
    parent.total += 1
    if checked { parent.checked += 1 }
  }
  var orderedChildren: [ChangeNode] {
    children.values.sorted {
      $0.folder != $1.folder ? $0.folder : $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
  }
  func select(_ on: Bool, in paths: inout Set<String>) {
    if folder {
      for child in children.values { child.select(on, in: &paths) }
    } else if on {
      paths.insert(path)
    } else {
      paths.remove(path)
    }
  }
}

// Pure sRGB custom checkbox: avoids macOS 27 NSButton(.switch) pulling in
// CoreUI/AttributeGraph nodes and extra permanent ColorSync LUTs on Changes open.
final class ChangeCheck: NSView {
  private static let checkedFill = C(0x2d6fd6)
  private static let disabledFill = C(0x3a4350)
  private static let borderOff = C(0x6e7681)
  private static let borderDisabled = C(0x4b515a)
  var state: NSControl.StateValue = .off { didSet { if state != oldValue { needsDisplay = true } } }
  var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true } } }
  var toggle: (() -> Void)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityRole(.checkBox)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    toggle?()
  }

  override func draw(_ dirtyRect: NSRect) {
    let box = NSRect(x: 2, y: 2, width: 14, height: 14)
    let path = NSBezierPath(roundedRect: box, xRadius: 3.2, yRadius: 3.2)
    if state == .off {
      base.setFill()
      path.fill()
      (isEnabled ? Self.borderOff : Self.borderDisabled).setStroke()
      path.lineWidth = 1.15
      path.stroke()
      return
    }
    (isEnabled ? Self.checkedFill : Self.disabledFill).setFill()
    path.fill()
    let mark = NSBezierPath()
    mark.lineWidth = 1.7
    mark.lineCapStyle = .round
    mark.lineJoinStyle = .round
    if state == .on {
      mark.move(to: NSPoint(x: 5.2, y: 9.1))
      mark.line(to: NSPoint(x: 7.7, y: 6.2))
      mark.line(to: NSPoint(x: 12.8, y: 12.0))
    } else {
      mark.move(to: NSPoint(x: 5.5, y: 9.0))
      mark.line(to: NSPoint(x: 12.5, y: 9.0))
    }
    (isEnabled ? srgbWhite : muted).setStroke()
    mark.stroke()
  }
}

private final class ChangeCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("ChangeCell")
  let arrow = NSImageView()
  let check = ChangeCheck()
  let icon = NSImageView()
  let name = label("", ink)
  let count = label("", muted)
  private var depth = 0
  private var isRoot = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.reuseID
    count.alignment = .right
    add(arrow, check, icon, name, count)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(
    _ row: Row, collapsed: Set<String>, committing: Bool, zoom: PaneZoom,
    onToggle: @escaping (ChangeNode) -> Void
  ) {
    let n = row[0] as! ChangeNode
    depth = row.num(1)
    isRoot = depth == 0
    let size = zoom.size
    check.state = n.checked == 0 ? .off : n.checked == n.total ? .on : .mixed
    check.isEnabled = n.total > 0 && !committing
    check.setAccessibilityLabel("Include " + row.str(2))
    check.toggle = { onToggle(n) }
    if n.folder && n.total > 0 {
      arrow.image = symbolImage(
        collapsed.contains(n.key) ? "chevron.right" : "chevron.down", pointSize: 9,
        weight: .semibold)
      arrow.contentTintColor = muted
      arrow.isHidden = false
    } else {
      arrow.image = nil
      arrow.isHidden = true
    }
    let style = ExplorerIcon.style(n.name, folder: n.folder, expanded: !collapsed.contains(n.key))
    if !isRoot {
      icon.image = symbolImage(style.symbol, pointSize: min(16, size), weight: .regular)
      icon.isHidden = false
    } else {
      icon.image = nil
      icon.isHidden = true
    }
    icon.contentTintColor = n.folder ? muted : style.color
    let c: C =
      n.folder
      ? ink
      : n.status.contains("D") || n.status.contains("U")
        ? red : ["A", "??"].contains(n.status) ? green : accent
    name.stringValue = row.str(2)
    name.textColor = c
    name.font = uiFont(size, isRoot ? .semibold : .regular)
    count.stringValue = n.folder ? String(n.total) : n.status == "??" ? "?" : n.status
    count.textColor = n.folder ? muted : c
    count.font = uiFont(min(13, zoom.labelSize), .medium)
    toolTip = n.path.isEmpty ? n.name : n.path
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let h = bounds.height
    let w = bounds.width
    let x = min(CGFloat(depth) * 13, w * 0.27) + 3
    arrow.place(x, 0, 12, h)
    check.place(x + 16, (h - 18) / 2, 18, 18)
    icon.place(x + 36, 0, 19, h)
    let start = x + (isRoot ? 38 : 60)
    name.place(start, 2, w - start - 41, h - 4)
    count.place(w - 39, (h - 17) / 2, 30, 17)
  }
}

final class Changes: Surface, NSTextViewDelegate {
  weak var project: Project?
  let list = List(.localChanges), message = NSTextView(), box = NSScrollView()
  let title = label("Commit message", ink), hint = label("⌘D  Diff"), feedback = label()
  var selected = Set<String>(), collapsed = Set<String>(), committing = false
  var paths = [String]()
  lazy var commit = Button("Commit") { [weak self] in self?.commitSelection() }
  lazy var refresh = Button("") { [weak self] in self?.project?.refreshGit() }
  lazy var fold = Button("") { [weak self] in
    guard let s = self else { return }
    if s.collapsed.isEmpty {
      s.collapsed = ["Changes/", "Unversioned/"]
    } else {
      s.collapsed.removeAll()
    }
    s.reload()
  }
  var node: ChangeNode? { list.item.first as? ChangeNode }
  override init(frame: NSRect) {
    super.init(frame: frame)
    fillColor = chrome
    for (b, symbol, tip) in [
      (refresh, "arrow.clockwise", "Refresh changes"),
      (fold, "arrow.up.and.down.text.horizontal", "Collapse or expand groups"),
    ] {
      b.image = symbolImage(symbol, pointSize: 13)
      b.toolTip = tip
    }
    box.documentView = message
    box.hasVerticalScroller = true
    box.autohidesScrollers = true
    box.backgroundColor = base
    message.backgroundColor = base
    message.isRichText = false
    message.isAutomaticQuoteSubstitutionEnabled = false
    message.isAutomaticDashSubstitutionEnabled = false
    message.isAutomaticTextReplacementEnabled = false
    message.isAutomaticSpellingCorrectionEnabled = false
    message.isContinuousSpellCheckingEnabled = false
    message.isAutomaticLinkDetectionEnabled = false
    message.layoutManager?.backgroundLayoutEnabled = false
    message.font = uiFont(13)
    message.textColor = ink
    message.insertionPointColor = ink
    message.textContainerInset = NSSize(width: 6, height: 7)
    message.autoresizingMask = [.width]
    message.isVerticallyResizable = true
    message.allowsUndo = true
    message.undoManager?.levelsOfUndo = 50
    message.delegate = self
    commit.toolTip = "Commit checked files, including all edits in each file"
    add(refresh, fold, hint, list, title, box, commit, feedback)
    list.render = { [weak self] _, row in self?.cell(row) ?? NSView() }
    list.reuse = { [weak self] table, _, row in
      guard let s = self else { return NSView() }
      let v =
        (table.makeView(withIdentifier: ChangeCell.reuseID, owner: nil) as? ChangeCell)
        ?? ChangeCell(frame: .zero)
      v.configure(
        row, collapsed: s.collapsed, committing: s.committing, zoom: s.list.zoom
      ) { [weak s] node in s?.toggle(node) }
      return v
    }
    list.table.target = self
    list.table.action = #selector(click)
    list.table.doubleAction = #selector(doubleClick)
    let right = NSClickGestureRecognizer(target: self, action: #selector(contextMenu(_:)))
    right.buttonMask = 2
    list.table.addGestureRecognizer(right)
    updateButton()
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    refresh.place(7, h - 31, 28, 27)
    fold.place(39, h - 31, 28, 27)
    hint.place(w - 86, h - 26, 74, 18)
    let mh = min(130, max(48, h * 0.18))
    list.place(0, mh + 83, w, h - mh - 117)
    title.place(12, mh + 57, w - 26, 20)
    box.place(10, 47, w - 22, mh)
    message.minSize = NSSize(width: 0, height: mh)
    message.setFrameSize(
      NSSize(width: box.contentSize.width, height: max(mh, message.frame.height)))
    commit.place(10, 9, 104, 29)
    feedback.place(121, 14, w - 137, 19)
  }
  func textDidChange(_ notification: Notification) { updateButton() }
  func updateButton() {
    let enabled =
      !committing && !selected.isEmpty
      && !message.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    commit.isEnabled = enabled
    commit.title =
      committing ? "Committing…" : selected.isEmpty ? "Commit" : "Commit (\(selected.count))"
    commit.bg(enabled ? C(0x2865c7) : edge)
    if message.isEditable == committing { message.isEditable = !committing }
  }
  func reload() {
    guard let p = project else { return }
    let old = list.items.count == 1 && node?.total == 0 ? nil : node?.key
    selected.formIntersection(p.local.map { $0.str(0) })
    let tracked = ChangeNode("Changes", "", "", "Changes")
    let new = ChangeNode("Unversioned", "", "", "Unversioned")
    for row in p.local {
      let path = row.str(0)
      let status = row.str(1)
      let parent = status == "??" ? new : tracked
      parent.add(path, status: status, checked: selected.contains(path))
    }
    var rows = Rows()
    paths = []
    func visit(_ item: ChangeNode, _ depth: Int, _ visible: Bool) {
      var node = item
      var display = node.name
      while depth > 0, node.children.count == 1, let next = node.children.values.first, next.folder,
        display.count + next.name.count < 19
      {
        node = next
        display += "/" + node.name
      }
      if visible { rows.append([node, depth, display]) }
      if !node.folder {
        paths.append(node.path)
        return
      }
      for child in node.orderedChildren {
        visit(child, depth + 1, visible && !collapsed.contains(node.key))
      }
    }
    visit(tracked, 0, true)
    if new.total > 0 { visit(new, 0, true) }
    list.items = rows
    list.pick(
      rows.firstIndex { ($0.first as? ChangeNode)?.key == old } ?? rows.firstIndex {
        ($0.first as? ChangeNode)?.folder == false
      } ?? 0)
    hint.stringValue = p.local.isEmpty ? (p.repo.isEmpty ? "No Git" : "Clean") : "⌘D  Diff"
    updateButton()
  }
  func cell(_ row: Row) -> NSView {
    let v = ChangeCell(frame: .zero)
    v.configure(
      row, collapsed: collapsed, committing: committing, zoom: list.zoom
    ) { [weak self] node in self?.toggle(node) }
    return v
  }
  func toggle(_ n: ChangeNode) {
    guard !committing else { return }
    n.select(n.checked != n.total, in: &selected)
    feedback.stringValue = ""
    reload()
  }
  func expand(_ n: ChangeNode) {
    if !collapsed.insert(n.key).inserted { collapsed.remove(n.key) }
    reload()
  }
  @objc func contextMenu(_ gesture: NSClickGestureRecognizer) {
    let t = list.table
    let point = gesture.location(in: t)
    let index = t.row(at: point)
    guard index >= 0 else { return }
    list.pick(index)
    window?.makeFirstResponder(t)
    if let actions = menuForSelection() { actions.popUp(positioning: nil, at: point, in: t) }
  }
  func menuForSelection() -> NSMenu? {
    guard let n = node, let p = project else { return nil }
    var choices: [(String, () -> Void)] = [
      (n.checked == n.total ? "Exclude from Commit" : "Include in Commit", { self.toggle(n) })
    ]
    if !n.folder {
      let full = p.repo + "/" + n.path
      choices += [
        ("Show Diff    ⌘D", { self.diff() }), ("Copy Relative Path", { copyText(n.path) }),
        ("Copy Absolute Path", { copyText(full) }),
      ]
      if fm.fileExists(atPath: full) { choices.append(("Open File", { p.openFile(full) })) }
    }
    return makeActionMenu(choices)
  }
  @objc func click() {
    guard list.table.clickedRow >= 0, let n = node else { return }
    if n.folder { expand(n) }
  }
  @objc func doubleClick() { if node?.folder == false { diff() } }
  func diff() {
    guard let n = node, let p = project, !p.repo.isEmpty else { return }
    if n.folder {
      expand(n)
      return
    }
    if let i = paths.firstIndex(of: n.path), p.save() { p.diff(paths, i, "HEAD", "local") }
  }
  func handle(_ key: String) -> Bool {
    if key == "esc" {
      project?.focusTree()
      project?.focusEditor()
      return true
    }
    guard let n = node else { return false }
    let i = list.index
    let depth = list.item.num(1)
    switch key {
    case " ": toggle(n)
    case "enter", "@d", "diff": diff()
    case "@c": copyText(n.path)
    case "up": list.pick(i - 1)
    case "down": list.pick(i + 1)
    case "right":
      if n.folder && collapsed.contains(n.key) {
        expand(n)
      } else if i + 1 < list.items.count && list.items[i + 1].num(1) > depth {
        list.pick(i + 1)
      }
    case "left":
      if n.folder && !collapsed.contains(n.key) {
        expand(n)
      } else if let j = list.items[..<i].lastIndex(where: { $0.num(1) < depth }) {
        list.pick(j)
      }
    default: return false
    }
    return true
  }
  func commitSelection() {
    guard commit.isEnabled, let p = project, !p.branchBusy, !p.repo.isEmpty, p.save() else { return }
    let chosen = p.local.filter { selected.contains($0.str(0)) }
    guard !chosen.isEmpty else { return }
    if chosen.contains(where: { $0.str(1).count > 1 && $0.str(1) != "??" }),
      alert(
        "Some files have both staged and unstaged changes. Commit the entire contents of each checked file?",
        ["Cancel", "Commit Whole Files"]) != 1
    {
      return
    }
    committing = true
    feedback.stringValue = ""
    reload()
    work(
      "commit",
      ["p": p.repo, "revision": p.revision, "selected": chosen, "message": message.string]
    ) { [weak self] r in
      guard let s = self else { return }
      s.committing = false
      if r.error.isEmpty {
        s.message.string = ""
        s.selected.removeAll()
        s.feedback.stringValue = "Committed"
        s.feedback.textColor = green
        s.feedback.toolTip = r.value as? String
      } else {
        alert("Git commit failed\n\n" + r.error)
      }
      s.reload()
      s.project?.refreshGit()
    }
  }
}
