import Cocoa

final class ActionPalette: NSObject, NSWindowDelegate, NSSearchFieldDelegate {
  enum Tab: String, CaseIterable {
    case classes = "Classes"
    case files = "Files"
    case actions = "Actions"
  }
  let win = makeWindow("Search", 850, 605)
  let layoutID = "search.tabs"
  private let underline = NSView(), separator = Surface()
  private static let symbols = [
    "PE": "app", "File": "folder", "Edit": "pencil", "View": "textformat.size",
    "Navigate": "arrow.triangle.turn.up.right.diamond", "Git": "arrow.triangle.branch",
    "Git Log": "clock", "Project": "folder", "Window": "macwindow",
    "Editor": "doc.text", "Diff": "rectangle.split.2x1", "Local Changes": "square.and.pencil",
  ]
  private var buttons = [Button]()
  private(set) var tab = Tab.actions
  private var searchPanel: Finder?
  var finder: Finder? { tab == .actions ? nil : searchPanel }
  private var renderedQuery: String?
  private weak var project: Project?
  private var trackingLayout = false
  let query = NSSearchField(), results = List(.findAction, base), status = label()
  weak var owner: NSWindow?
  private struct Entry {
    let name, nameLower, section, hint, aliases, searchableLower: String
    let run: () -> Void
    let historyID: String
  }
  private var entries = [Entry]()
  private let historyKey = "search.recentActions"
  private var recentActions: [String] {
    get { UserDefaults.standard.stringArray(forKey: historyKey) ?? [] }
    set { UserDefaults.standard.set(newValue, forKey: historyKey) }
  }
  private func add(
    _ name: String, _ section: String, _ hint: String = "", aliases: String = "",
    _ run: @escaping () -> Void
  ) {
    let searchable = "\(name) \(section) \(hint) \(aliases)".lowercased()
    entries.append(
      Entry(
        name: name, nameLower: name.lowercased(), section: section, hint: hint, aliases: aliases,
        searchableLower: searchable, run: run, historyID: section + "\u{1f}" + name))
  }

  private final class ActionRowCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("ActionRowCell")
    let icon = NSImageView()
    let name = label("", ink)
    let hint = label("")
    let section = label("")
    private var zoomSize: CGFloat = 13
    private var zoomLabelSize: CGFloat = 12
    private var hasHint = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      identifier = Self.reuseID
      name.lineBreakMode = .byTruncatingTail
      hint.alignment = .right
      section.alignment = .right
      add(icon, name, hint, section)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: Row, zoom: PaneZoom) {
      let title = row.str(0)
      let hintStr = row.str(2)
      let sectionStr = row.str(3)
      zoomSize = zoom.size
      zoomLabelSize = zoom.labelSize
      hasHint = !hintStr.isEmpty
      let symbol = title == "Restart PE" ? "arrow.clockwise" : ActionPalette.symbols[sectionStr] ?? "command"
      icon.image = symbolImage(symbol, pointSize: zoom.labelSize, weight: .regular)
      icon.contentTintColor = title == "Restart PE" ? accent : muted
      name.stringValue = title
      name.font = uiFont(zoom.size + 1)
      name.toolTip = title
      hint.stringValue = hintStr
      hint.font = uiFont(zoom.labelSize)
      hint.textColor = hintStr == "ON" ? accent : muted
      section.stringValue = sectionStr
      section.font = hint.font
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let iconSize = zoomSize + 5
      let start = iconSize + 20
      let hintWidth: CGFloat = hasHint ? max(88, ceil(hint.intrinsicContentSize.width) + 10) : 0
      let sectionWidth = min(zoomLabelSize * 11, bounds.width * 0.27)
      section.isHidden = bounds.width < zoomSize * 25
      let sectionX = bounds.width - 14 - (section.isHidden ? 0 : sectionWidth)
      let hintX = sectionX - hintWidth - 14
      func center(_ height: CGFloat) -> CGFloat { floor((bounds.height - height) / 2) }
      icon.place(10, center(iconSize), iconSize, iconSize)
      let line = ceil(name.intrinsicContentSize.height)
      let small = ceil(section.intrinsicContentSize.height)
      name.place(start, center(line), hintX - start - 10, line)
      hint.place(hintX, center(small), hintWidth, small)
      section.place(sectionX, center(small), sectionWidth, small)
    }
  }

  override init() {
    super.init()
    win.delegate = self
    let view = Surface()
    win.contentView = view
    view.fillColor = chrome
    for item in Tab.allCases {
      let button = Button(item.rawValue) { [weak self] in self?.selectTab(item) }
      button.toolTip = [Tab.classes: "⌘O", .files: "⌃⌘O", .actions: "⇧⌘A"][item]
      buttons.append(button)
      view.addSubview(button)
    }
    separator.fillColor = C(0x46494e)
    underline.bg(accent)
    view.add(separator, underline, query, results, status)
    view.resize = { [weak self, weak view] in
      guard let s = self, let bounds = view?.bounds else { return }
      let fieldHeight = s.results.zoom.rowHeight + 3
      let footer = s.results.zoom.rowHeight - 1
      let tabHeight = s.results.zoom.rowHeight + 8
      let tabY = bounds.height - tabHeight
      var x: CGFloat = 12
      for (item, button) in zip(Tab.allCases, s.buttons) {
        let width = min(
          floor((bounds.width - 24) / 3), ceil(button.intrinsicContentSize.width) + 24)
        button.place(x, tabY + 2, width, tabHeight - 4)
        button.contentTintColor = item == s.tab ? ink : muted
        if item == s.tab { s.underline.place(x, tabY, width, 3) }
        x += width
      }
      s.separator.place(0, tabY, bounds.width, 1)
      s.query.place(12, tabY - fieldHeight - 9, bounds.width - 24, fieldHeight)
      s.finder?.view.place(0, 0, bounds.width, s.query.frame.minY - 10)
      s.results.place(0, footer, bounds.width, s.query.frame.minY - footer - 10)
      s.status.place(14, 4, bounds.width - 28, footer - 8)
    }
    query.placeholderString = "Search actions…"
    query.delegate = self
    applyZoom()
    query.focusRingType = .none
    results.scrollerStyle = .overlay
    status.alignment = .center
    results.render = { [weak self] _, row in
      guard let zoom = self?.results.zoom else { return NSView() }
      let cell = ActionRowCell(frame: .zero)
      cell.configure(row, zoom: zoom)
      return cell
    }
    results.reuse = { [weak self] table, _, row in
      guard let zoom = self?.results.zoom else { return NSView() }
      let cell =
        (table.makeView(withIdentifier: ActionRowCell.reuseID, owner: nil) as? ActionRowCell)
        ?? ActionRowCell(frame: .zero)
      cell.configure(row, zoom: zoom)
      return cell
    }
    results.open = { [weak self] _ in self?.run() }
  }
  private func applyZoom() {
    for button in buttons {
      button.font = uiFont(min(32, results.zoom.size + 1), .medium)
    }
    query.font = uiFont(results.zoom.size + 2)
    query.currentEditor()?.font = query.font
    status.font = uiFont(results.zoom.labelSize)
    win.contentView?.needsLayout = true
    win.contentView?.layoutSubtreeIfNeeded()
  }
  func updateZoom(_ delta: Int) {
    if let finder, win.firstResponder === finder.preview.1 {
      finder.preview.1.updateZoom(delta)
      return
    }
    results.updateZoom(delta)
    searchPanel?.results.updateZoom(delta)
    applyZoom()
    if results.index >= 0 { results.table.scrollRowToVisible(results.index) }
  }
  func collect(_ menu: NSMenu, _ section: String) {
    for item in menu.items where !item.isSeparatorItem && !item.isHidden {
      if let submenu = item.submenu {
        collect(submenu, submenu.title)
      } else if let selector = item.action {
        let key = item.keyEquivalent
        let flags = item.keyEquivalentModifierMask
        let parts = item.title.components(separatedBy: "    ")
        let title = parts[0]
        var hint = parts.dropFirst().first ?? ""
        if !key.isEmpty {
          hint = flags.contains(.control) ? "⌃" : ""
          if flags.contains(.option) { hint += "⌥" }
          if flags.contains(.shift) || key.first?.isUppercase == true { hint += "⇧" }
          if flags.contains(.command) { hint += "⌘" }
          hint += key.uppercased()
        }
        let aliases =
          ["Filter Git Commits by Message": "Focus Text Filter", "Restart PE": "Relaunch"][title]
          ?? ""
        add(title, section, hint, aliases: aliases) {
          NSApp.sendAction(selector, to: item.target, from: item)
        }
      }
    }
  }
  func prepare(_ p: Project, _ window: NSWindow) {
    resetFinder(for: p)
    renderedQuery = nil
    project = p
    owner = window
    entries.removeAll(keepingCapacity: true)
    for group in NSApp.mainMenu?.items ?? [] {
      if let menu = group.submenu { collect(menu, menu.title) }
    }
    if let d = p.difference, d.win === window {
      for (name, key, hint) in [
        ("Next Difference", "f7", "F7"), ("Previous Difference", "$f7", "⇧F7"),
        ("Switch Diff Side", "^$tab", "⌃⇧Tab"), ("Find", "@f", "⌘F"),
        ("Find Next", "@g", "⌘G"), ("Find Previous", "$@g", "⇧⌘G"), ("Close Diff", "@w", "⌘W"),
      ] {
        entries.removeAll { $0.name == name && $0.section == "Navigate" }
        add(name, "Diff", hint) { _ = d.handle(key) }
      }
      for button in [d.ignore, d.fold] {
        add(button.title, "Diff", button.state == .on ? "ON" : "OFF") { button.performClick(nil) }
      }
    }
    if let f = p.finder, f.win === window, !f.names {
      add("Choose Search Directory…", f.mode) { f.chooseDirectory() }
      if f.replace && f.ready && !f.changing {
        add("Replace All…", f.mode) { f.apply() }
      }
      for (name, button) in [
        ("Regex", f.regex), ("Match Case", f.sensitive), ("Whole Words", f.word),
      ] {
        add(name, f.mode, button.state == .on ? "ON" : "OFF") { button.performClick(nil) }
      }
    }
    if window === p.win {
      if !p.path.isEmpty && !p.large {
        add("Annotate with Git Blame", "Editor", p.code.blame == nil ? "OFF" : "ON") {
          p.toggleBlame()
        }
      }
      if !p.repo.isEmpty {
        add("Git Branches…", "Git") { p.showBranches() }
        for (id, name, _, hint) in BranchMenu.actions {
          add(name, "Git", hint) { p.branchAction(id) }
        }
        add("Refresh", "Git Log") {
          p.refreshGit()
          if p.showGit { p.getLog() }
        }
        func filter(_ name: String, _ run: @escaping (LogFilters) -> Void) {
          add(name, "Git Log") {
            if !p.showGit { p.setMode("Log") }
            p.win.contentView?.layoutSubtreeIfNeeded()
            run(p.logFilters)
          }
        }
        filter("Filter by Branch…") { $0.chooseList(true) }
        filter("Filter by User…") { $0.chooseList(false) }
        filter("Filter by Date…") { $0.dates() }
        if !p.showGit || p.mode == "Log" { filter("Filter by Paths…") { $0.pathMenu() } }
        filter("Sort Commits…") { $0.sortMenu() }
        filter("Reset Filters") { $0.reset() }
      }
      if p.showChanges {
        add("Refresh Changes", "Local Changes") { p.changes.refresh.performClick(nil) }
        let title = p.changes.collapsed.isEmpty ? "Collapse Groups" : "Expand Groups"
        add(title, "Local Changes") { p.changes.fold.performClick(nil) }
        add("Focus Commit Message", "Local Changes") { p.win.makeFirstResponder(p.changes.message) }
      }
      if p.showChanges, window.firstResponder === p.changes.list.table,
        let menu = p.changes.menuForSelection()
      {
        collect(menu, "Local Changes")
      }
      if p.gitFocused {
        let list = window.firstResponder === p.files.table ? p.files : p.log
        if !list.item.isEmpty { collect(p.gitMenu(list), "Git") }
      }
      if !p.standalone {
        let i =
          window.firstResponder === p.tree.table
          ? p.tree.index : p.tree.items.firstIndex { $0.str(0) == p.path } ?? -1
        collect(p.treeMenu(i), "Project")
      }
      if p.large {
        add("Follow File", "Editor") { p.tail.performClick(nil) }
        add("Go to Start of File", "Editor", "⌘↑") { p.page(0) }
        add("Go to End of File", "Editor", "⌘↓") { p.page(p.lines - 32) }
        add("Page Up", "Editor") { p.advancePage(-32) }
        add("Page Down", "Editor") { p.advancePage(32) }
      }
    }
    query.stringValue = ""
    selectTab(.actions)
  }

  private func resetFinder(for p: Project? = nil) {
    guard let panel = searchPanel else { return }
    panel.cancelSearch()
    if let p {
      panel.project = p
      panel.directory.stringValue = p.root
    }
    if !panel.results.items.isEmpty { panel.results.items = [] }
    if panel.preview.1.body.length > 0 { panel.preview.1.load("", colorizeNow: false) }
    panel.source.stringValue = ""
    panel.status.stringValue = ""
    panel.view.isHidden = true
  }

  func selectTab(_ item: Tab) {
    guard let project else { return }
    tab = item
    results.isHidden = item != .actions
    status.isHidden = results.isHidden
    if item == .actions {
      searchPanel?.cancelSearch()
      searchPanel?.view.isHidden = true
      query.placeholderString = "Search actions…"
    } else {
      let mode = item == .classes ? "Go to Class" : "Go to File"
      if searchPanel == nil {
        let panel = Finder(project, mode, host: win)
        panel.results.open = { [weak self] _ in self?.run() }
        win.contentView?.addSubview(panel.view)
        searchPanel = panel
      }
      searchPanel?.setSearchMode(mode)
      searchPanel?.view.isHidden = false
      query.placeholderString = searchPanel?.query.placeholderString
    }
    win.contentView?.needsLayout = true
    if win.isVisible { win.makeFirstResponder(query) }
    update()
  }

  func restoreLayout(_ layouts: WindowLayouts) {
    guard let owner else { return }
    let frame = owner.frame
    let size = win.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 850, height: 605)).size
    var initial = NSRect(
      x: frame.midX - size.width / 2, y: frame.maxY - size.height - 50,
      width: size.width, height: size.height)
    if layouts.value(layoutID) == nil, let project {
      initial = layouts.setup.restored(layouts.value("find." + project.prefs), fallback: initial)
    }
    layouts.restore(win, id: layoutID, fallback: initial)
  }
  func saveLayout() {
    if trackingLayout { app.layouts.save(win, id: layoutID) }
  }
  func windowDidMove(_ notification: Notification) {
    if trackingLayout { app.layouts.schedule(win, id: layoutID) }
  }
  func windowDidEndLiveResize(_ notification: Notification) { saveLayout() }
  func windowDidResize(_ notification: Notification) {
    if trackingLayout { app.layouts.schedule(win, id: layoutID) }
  }
  func show(_ p: Project, _ window: NSWindow, tab: Tab = .actions) {
    prepare(p, window)
    restoreLayout(app.layouts)
    if tab != .actions { selectTab(tab) }
    trackingLayout = true
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(query)
  }
  func controlTextDidChange(_ obj: Notification) { update() }
  func update() {
    if let finder {
      finder.query.stringValue = query.stringValue
      finder.update()
      return
    }
    guard renderedQuery != query.stringValue else { return }
    renderedQuery = query.stringValue
    let words = query.stringValue.lowercased().split(whereSeparator: { $0.isWhitespace })
    let ranked: [Int]
    if words.isEmpty {
      let recent = recentActions
      var order = [String: Int](minimumCapacity: recent.count)
      for (idx, id) in recent.enumerated() where order[id] == nil { order[id] = idx }
      let fallback = recent.count
      let ranks = entries.map { order[$0.historyID] ?? fallback }
      ranked = entries.indices.sorted { ranks[$0] < ranks[$1] }
    } else {
      let prefix = words.joined(separator: " ")
      ranked = entries.indices.filter { i in
        let s = entries[i].searchableLower
        return words.allSatisfy { s.contains($0) }
      }.sorted { i, j in
        entries[i].nameLower.hasPrefix(prefix) && !entries[j].nameLower.hasPrefix(prefix)
      }
    }
    results.items = ranked.map { [entries[$0].name, $0, entries[$0].hint, entries[$0].section] }
    results.pick(0)
    status.stringValue =
      results.items.isEmpty ? "No matching actions" : "↑ ↓  Select      ↩  Run      Esc  Cancel"
  }
  func run() {
    if let finder {
      let row = finder.results.item
      guard !row.isEmpty, let project else { return }
      dismiss()
      project.win.makeKeyAndOrderFront(nil)
      project.openFile(row.str(0), max(0, row.num(1) - 1), row.num(4), row.num(5))
      return
    }
    guard results.index >= 0 else { return }
    let index = results.item.num(1)
    guard entries.indices.contains(index) else { return }
    let entry = entries[index]
    // Record before dispatch so Restart and Quit are remembered too.
    recentActions = [entry.historyID] + recentActions.filter { $0 != entry.historyID }.prefix(9)
    dismiss()
    entry.run()
  }
  func dismiss() {
    let previous = owner
    win.close()
    previous?.makeKeyAndOrderFront(nil)
  }
  private func finish() {
    saveLayout()
    trackingLayout = false
    resetFinder()
    results.items = []
    entries.removeAll()
    DispatchQueue.main.async { reclaimMemory() }
  }
  func windowWillClose(_ notification: Notification) { finish() }
  func windowDidResignKey(_ notification: Notification) {
    finish()
    if win.isVisible { win.orderOut(nil) }
  }
  func handle(_ key: String, code: UInt16 = 0) -> Bool {
    if let delta = zoomCommand(key, code) {
      updateZoom(delta)
      return true
    }
    switch key {
    case "@o": selectTab(.classes)
    case "^@o": selectTab(.files)
    case "@k", "$@a": if tab == .actions { dismiss() } else { selectTab(.actions) }
    case "tab", "$tab", "^tab", "^$tab":
      let all = Tab.allCases
      let i = all.firstIndex(of: tab) ?? 0
      selectTab(all[(i + (key.contains("$") ? all.count - 1 : 1)) % all.count])
    case "up", "down":
      let list = finder?.results ?? results
      list.pick(list.index + (key == "up" ? -1 : 1))
    case "enter": run()
    case "esc", "@w": dismiss()
    case "@2":
      let p = app.projects.first {
        $0.win === owner || $0.finder?.win === owner || $0.difference?.win === owner
      }
      dismiss()
      p?.win.makeKeyAndOrderFront(nil)
      p?.focusEditor()
    default: return false
    }
    return true
  }
}
