import Cocoa

final class Finder: NSObject, NSWindowDelegate, NSTextFieldDelegate {
  let win: NSWindow, view = Surface(), query = NSSearchField(), directory = NSTextField(),
    mask = NSTextField(), replacement = NSTextField(), status = label(),
    source = label(), results: List,
    preview = Code.make(false, role: .preview)
  let regex = NSButton(checkboxWithTitle: ".*  Regex", target: nil, action: nil),
    sensitive = NSButton(checkboxWithTitle: "Aa  Case", target: nil, action: nil),
    word = NSButton(checkboxWithTitle: "Word", target: nil, action: nil)
  private(set) var mode: String
  let ticket = UUID().uuidString
  weak var project: Project?
  var gen = 0, ready = false, changing = false
  var names: Bool { mode != "Find in Files" && mode != "Replace in Files" }
  var replace: Bool { mode == "Replace in Files" }
  private let embedded: Bool
  init(_ parent: Project, _ m: String, host: NSWindow? = nil) {
    project = parent
    mode = m
    embedded = host != nil
    results = List(embedded ? .findAction : .results, base)
    win = host ?? makeWindow(m, 850, 605)
    super.init()
    if !embedded {
      win.delegate = self
      win.contentView = view
    }
    query.isHidden = embedded
    view.fillColor = chrome
    directory.stringValue = parent.root
    mask.placeholderString = "*.rs, *.py"
    query.placeholderString = m == "Go to Class" ? "Search classes and types by name" : m
    query.focusRingType = .none
    query.font = uiFont(14)
    source.isHidden = m != "Go to Class"
    source.lineBreakMode = .byTruncatingHead
    preview.0.scrollerStyle = .overlay
    results.scrollerStyle = .overlay
    replacement.placeholderString = "Replace with"
    let browse = Button("Choose…") { [weak self] in self?.chooseDirectory() }
    let run = Button("Replace All…") { [weak self] in self?.apply() }
    run.bg(C(0x355885))
    for t in [query, directory, mask, replacement] as [NSTextField] { t.delegate = self }
    for c in [regex, sensitive, word] {
      c.target = self
      c.action = #selector(update)
    }
    view.add(
      query, directory, browse, mask, regex, sensitive, word, replacement, run, status, results,
      source, preview.0)
    for v in [directory, browse, mask, regex, sensitive, word] as [NSView] { v.isHidden = names }
    run.isHidden = !replace
    replacement.isHidden = !replace
    view.resize = { [weak self] in
      guard let s = self else { return }
      let w = s.view.bounds.width
      let h = s.view.bounds.height
      s.query.place(14, h - 42, s.names ? w - 28 : w - 298, 26)
      s.regex.place(w - 270, h - 42, 94, 26)
      s.sensitive.place(w - 173, h - 42, 92, 26)
      s.word.place(w - 83, h - 42, 80, 26)
      s.directory.place(14, h - 76, w - 280, 25)
      browse.place(w - 264, h - 76, 86, 25)
      s.mask.place(w - 166, h - 76, 150, 25)
      s.replacement.place(14, h - 110, w - 160, 25)
      run.place(w - 135, h - 110, 119, 25)
      let top = s.embedded ? h : h - (s.names ? 52 : s.replace ? 120 : 86)
      let divider = floor(top * 0.43 + 20)
      let header: CGFloat = s.source.isHidden ? 1 : 30
      s.results.place(0, divider, w, top - divider)
      s.source.place(16, divider - 24, w - 32, 18)
      s.preview.0.place(0, 25, w, divider - 25 - header)
      s.status.place(12, 3, w - 24, 19)
    }
    results.render = { [weak self] _, row in
      guard let s = self else { return NSView() }
      if s.mode == "Go to Class" { return classResult(row, s.results.zoom) }
      if s.mode == "Go to File" { return fileResult(row, s.results.zoom) }
      return plainResult(row, names: s.names, zoom: s.results.zoom)
    }
    results.reuse = { [weak self] table, _, row in
      guard let s = self else { return NSView() }
      if s.mode == "Go to Class" {
        let cell =
          (table.makeView(withIdentifier: ClassResultCell.reuseID, owner: nil) as? ClassResultCell)
          ?? ClassResultCell(frame: .zero)
        cell.configure(row, s.results.zoom)
        return cell
      }
      if s.mode == "Go to File" {
        let cell =
          (table.makeView(withIdentifier: FileResultCell.reuseID, owner: nil) as? FileResultCell)
          ?? FileResultCell(frame: .zero)
        cell.configure(row, s.results.zoom)
        return cell
      }
      let cell =
        (table.makeView(withIdentifier: PlainResultCell.reuseID, owner: nil) as? PlainResultCell)
        ?? PlainResultCell(frame: .zero)
      cell.configure(row, names: s.names, zoom: s.results.zoom)
      return cell
    }
    results.select = { [weak self] _ in self?.showPreview() }
    results.open = { [weak self] _ in self?.open() }
    if !names, parent.code.selectedRange().length < 150 {
      query.stringValue = parent.code.body.substring(with: parent.code.selectedRange())
    }
  }
  func setSearchMode(_ name: String) {
    precondition(embedded)
    mode = name
    source.isHidden = name != "Go to Class"
    query.placeholderString = source.isHidden ? name : "Search classes and types by name"
    view.needsLayout = true
  }
  func chooseDirectory() {
    if let path = choose() {
      directory.stringValue = path
      update()
    }
  }
  func present() {
    if let p = project {
      app.layouts.restore(win, id: layoutID, fallback: centered(over: p.win.frame))
    }
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(query)
    update()
  }
  func controlTextDidChange(_ obj: Notification) { update() }
  func args() -> Dict {
    [
      "ticket": ticket, "gen": gen, "q": query.stringValue, "names": names,
      "p": directory.stringValue, "filter": mask.stringValue, "word": word.state == .on,
      "sensitive": sensitive.state == .on, "regex": regex.state == .on,
    ]
  }
  @objc func update() {
    guard let p = project, !changing else { return }
    gen += 1
    let token = gen
    ready = false
    call("ticket", ["ticket": ticket, "gen": gen])
    let q = query.stringValue
    if !results.items.isEmpty { results.items = [] }
    if preview.1.body.length > 0 { preview.1.load("", colorizeNow: false) }
    source.stringValue = ""
    status.stringValue = ""
    var extras = Rows()
    if mode == "Recent Projects" || mode == "Search Everywhere" {
      extras += app.recent.map { [$0, 0, "Project    " + $0] }
    }
    if mode == "Recent Files" || mode == "Search Everywhere" {
      extras += p.recent.map { [$0, 1, "Recent    " + $0.rel(p.root)] }
    }
    if mode == "Search Everywhere" { extras += actions.map { [$0.1, -1, "Action    " + $0.0] } }
    extras = extras.filter { q.isEmpty || $0.str(2).localizedCaseInsensitiveContains(q) }
    if mode.hasPrefix("Recent") || q.isEmpty && !names {
      results.items = extras
      results.pick(0)
      return
    }
    status.stringValue = "Searching…"
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
      guard let s = self, s.gen == token, s.status.stringValue == "Searching…" else { return }
      s.status.stringValue = "Still searching. If this folder needs access, select it with Choose…"
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
      guard let s = self, s.gen == token else { return }
      work(s.mode == "Go to Class" ? "classes" : "search", s.args()) { [weak self] r in
        guard let s = self, s.gen == token else { return }
        if !r.error.isEmpty {
          s.status.stringValue = r.error
          return
        }
        let rows = r.row.rows(0)
        s.results.items = extras + rows
        s.results.pick(0)
        let limited = r.row[2] as? Bool ?? false
        s.ready = !limited && !rows.isEmpty
        s.status.stringValue =
          (s.results.items.count == 1 ? "1 result" : "\(s.results.items.count) results")
          + (limited ? " · limit reached, narrow the query" : "")
          + (r.row.num(1) > 0 ? "   ·   \(r.row.num(1)) skipped (large or unreadable)" : "")
      }
    }
  }
  func showPreview() {
    let r = results.item
    if !source.isHidden {
      source.stringValue = r.isEmpty ? "" : r.str(0).rel(project?.root ?? "")
      source.toolTip = r.str(0)
    }
    let n = r.num(1) - 1
    guard n >= 0 else {
      preview.1.load("", colorizeNow: false)
      return
    }
    let p = r.str(0)
    let slice = call("preview", ["p": p, "line": n]).row
    preview.1.offset = slice.num(0)
    preview.1.file = p
    preview.1.load(slice.str(1), colorizeNow: slice.isEmpty)
    if !slice.isEmpty { preview.1.jump(n - preview.1.offset, r.num(4), r.num(5)) }
  }
  func open() {
    let r = results.item
    guard !r.isEmpty else { return }
    let p = project
    win.close()
    if r.num(1) < 0 {
      _ = p?.handle(r.str(0))
    } else if r.num(1) == 0 {
      app.open(r.str(0))
    } else {
      p?.openFile(r.str(0), r.num(1) - 1, r.num(4), r.num(5))
    }
  }
  func apply() {
    guard ready, !changing else {
      NSSound.beep()
      return
    }
    var files = [String: String]()
    for row in results.items { files[row.str(0)] = row.str(3) }
    guard
      alert(
        "Replace all matches on \(results.items.count) lines in \(files.count) files under \(directory.stringValue)? This cannot be undone.",
        ["Cancel", "Replace All"]) == 1
    else { return }
    var a = args()
    a["files"] = files
    a["replacement"] = replacement.stringValue
    changing = true
    ready = false
    status.stringValue = "Replacing…"
    work("search", a) { [weak self] r in
      guard let s = self else { return }
      s.changing = false
      s.results.items = []
      s.status.stringValue =
        r.error.isEmpty
        ? "Processed \(r.row.num(3)) matching lines · \(r.row.num(1)) skipped" : r.error
      s.project?.poll()
    }
  }
  func handle(_ k: String) -> Bool {
    switch k {
    case "esc", "@w": win.performClose(nil)
    case "enter": open()
    case "up", "down": results.pick(results.index + (k == "up" ? -1 : 1))
    default: return false
    }
    return true
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool { !changing }
  func cancelSearch() {
    gen += 1
    call("ticket", ["ticket": ticket, "gen": -1])
  }
  func windowWillClose(_ notification: Notification) {
    app.layouts.save(win, id: layoutID)
    cancelSearch()
    project?.finder = nil
    project?.win.makeKeyAndOrderFront(nil)
    project?.win.makeFirstResponder(project?.code)
    DispatchQueue.main.async { reclaimMemory() }
  }
}

private final class PlainResultCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("PlainResultCell")
  let field = label("", ink)
  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.reuseID
    field.autoresizingMask = [.width, .height]
    addSubview(field)
  }
  required init?(coder: NSCoder) { fatalError() }
  func configure(_ row: Row, names: Bool, zoom: PaneZoom) {
    let text =
      names
      ? row.str(2)
      : "\(row.str(0).name):\(row.num(1))     \(row.str(2).trimmingCharacters(in: .whitespaces))"
    field.stringValue = "    " + text
    field.font = uiFont(zoom.labelSize)
    field.frame = bounds
    toolTip = row.str(0)
  }
  override func layout() {
    super.layout()
    field.frame = bounds
  }
}

private func plainResult(_ row: Row, names: Bool, zoom: PaneZoom) -> NSView {
  let text =
    names
    ? row.str(2)
    : "\(row.str(0).name):\(row.num(1))     \(row.str(2).trimmingCharacters(in: .whitespaces))"
  let l = label("    " + text, ink)
  l.font = uiFont(zoom.labelSize)
  l.toolTip = row.str(0)
  return l
}

private final class FileResultCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("FileResultCell")
  let icon = NSImageView()
  let name = label("", ink)
  let directory = label("")
  private var zoomSize: CGFloat = 13

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.reuseID
    directory.lineBreakMode = .byTruncatingHead
    add(icon, name, directory)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(_ row: Row, _ zoom: PaneZoom) {
    zoomSize = zoom.size
    let path = row.str(2) as NSString
    let baseName = path.lastPathComponent
    name.stringValue = baseName
    name.font = uiFont(zoom.size, .medium)
    directory.stringValue = path.deletingLastPathComponent
    directory.font = uiFont(zoom.labelSize)
    let style = ExplorerIcon.style(baseName, folder: false, expanded: false)
    icon.image = symbolImage(style.symbol, pointSize: zoom.labelSize, weight: .regular)
    icon.contentTintColor = style.color
    toolTip = row.str(0)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let start = zoomSize + 25
    let space = max(0, bounds.width - start - 14)
    let width =
      directory.stringValue.isEmpty
      ? space : min(space * 0.64, ceil(name.intrinsicContentSize.width) + 6)
    icon.place(10, 0, zoomSize + 5, bounds.height)
    let h = ceil(name.intrinsicContentSize.height)
    name.place(start, floor((bounds.height - h) / 2), width, h)
    directory.place(start + width + 8, floor((bounds.height - h) / 2), space - width - 8, h)
  }
}

private func fileResult(_ row: Row, _ zoom: PaneZoom) -> NSView {
  let cell = FileResultCell(frame: .zero)
  cell.configure(row, zoom)
  return cell
}

private final class ClassResultCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("ClassResultCell")
  private static let enumColor = C(0xddaa65)
  private static let ifaceColor = C(0x95c986)
  private static let objectColor = C(0xc49be9)
  private static let defaultColor = C(0x80b3ef)
  let badge = label("", ink)
  let name = label("", ink)
  let type = label("")
  let file = label("")
  private var diameter: CGFloat = 16

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.reuseID
    badge.alignment = .center
    file.alignment = .right
    add(badge, name, type, file)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(_ row: Row, _ zoom: PaneZoom) {
    let kind = row.str(3)
    let color: C
    switch kind {
    case "enum", "enum class": color = Self.enumColor
    case "interface", "trait", "protocol": color = Self.ifaceColor
    case "object", "actor": color = Self.objectColor
    default: color = Self.defaultColor
    }
    let size = zoom.labelSize
    diameter = ceil(size * 1.32)
    badge.stringValue = String(kind.prefix(1)).uppercased()
    badge.textColor = color
    badge.bg(color.withAlphaComponent(0.16))
    badge.layer?.cornerRadius = diameter / 2
    badge.font = uiFont(size * 0.8, .bold)
    name.stringValue = row.str(2)
    name.font = uiFont(size, .medium)
    type.stringValue = kind
    let subFont = uiFont(max(11, size - 1))
    type.font = subFont
    file.stringValue = row.str(0).name + ":" + String(row.num(1))
    file.font = subFont
    toolTip = row.str(0) + ":" + String(row.num(1))
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    let start = diameter + 20
    let split = floor(w * 0.47)
    badge.place(9, (h - diameter) / 2, diameter, diameter)
    for (field, x, width) in [
      (name, start, split - start - 8), (type, split, w * 0.17), (file, w * 0.65, w * 0.35 - 16),
    ] {
      let height = field.intrinsicContentSize.height
      field.place(x, (h - height) / 2, width, height)
    }
  }
}

func classResult(_ row: Row, _ zoom: PaneZoom) -> NSView {
  let cell = ClassResultCell(frame: .zero)
  cell.configure(row, zoom)
  return cell
}
