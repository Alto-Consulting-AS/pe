import Cocoa

private let ignoredFolders: Set<String> = [
  ".git", "node_modules", "target", ".idea", ".DS_Store", "__pycache__", ".build", "build",
]

private final class TreeRowCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("TreeRowCell")
  private static let ignoredColor = C(0xb2a569)
  private static let openDirColor = C(0xe5efff)
  private static let closedDirColor = C(0xd1dbee)
  let arrow = NSImageView()
  let icon = NSImageView()
  let name = label("", ink)
  private var leftOffset: CGFloat = 0
  private var listHeight: CGFloat = 24

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.reuseID
    name.autoresizingMask = [.width]
    add(arrow, icon, name)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(
    path p: String, dir: Bool, depth: Int, isOpen: Bool, status: String, zoom: PaneZoom,
    tableWidth: CGFloat
  ) {
    let textSize = zoom.size
    let h = zoom.rowHeight
    listHeight = h
    let scale = textSize / 13
    let x = CGFloat(depth) * min(21, 15 * scale) + 9
    let baseName = (p as NSString).lastPathComponent
    let style = ExplorerIcon.style(baseName, folder: dir, expanded: isOpen)
    if dir {
      arrow.image = symbolImage(
        isOpen ? "chevron.down" : "chevron.right", pointSize: 9 * scale, weight: .semibold)
      arrow.contentTintColor = isOpen ? ink : muted
      arrow.isHidden = false
    } else {
      arrow.image = nil
      arrow.isHidden = true
    }
    icon.image =
      symbolImage(style.symbol, pointSize: textSize, weight: .medium)
      ?? symbolImage("doc", pointSize: textSize, weight: .medium)
    icon.contentTintColor = style.color
    let color: C
    switch status {
    case "!!": color = Self.ignoredColor
    case "??", "A": color = green
    case "": color = dir ? (isOpen ? Self.openDirColor : Self.closedDirColor) : ink
    default: color = status.contains("U") || status.contains("D") ? red : accent
    }
    name.stringValue = baseName
    name.textColor = color
    name.font = uiFont(textSize, dir && isOpen ? .semibold : .regular)
    let sz = 16 * scale
    let top = (h - sz) / 2
    arrow.place(x, top, 10 * scale, sz)
    icon.place(x + 14 * scale, top, 17 * scale, sz)
    leftOffset = x + 37 * scale
    let width = bounds.width > 0 ? bounds.width : tableWidth
    name.place(leftOffset, 3, max(0, width - leftOffset - 8), h - 6)
    toolTip = p
  }
}

extension Project {
  func rebuild(_ reveal: String = "") {
    if standalone {
      tree.items = opened.map { [$0, false, 0] }
      return
    }
    var rows = Rows()
    func visit(_ folder: String, _ depth: Int) {
      guard depth < 80, let dir = opendir(folder) else { return }
      defer { closedir(dir) }
      var children = [(String, Bool)]()
      let prefix = folder == "/" ? "/" : folder + "/"
      while let entry = readdir(dir) {
        let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
          ptr.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
            String(cString: $0)
          }
        }
        if name == "." || name == ".." { continue }
        if !hidden && ignoredFolders.contains(name) { continue }
        let path = prefix + name
        let isDir: Bool
        switch Int32(entry.pointee.d_type) {
        case DT_DIR: isDir = true
        case DT_LNK, DT_REG: isDir = false
        default:
          var st = Darwin.stat()
          isDir = Darwin.lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
        }
        children.append((path, isDir))
      }
      for (p, d) in children.sorted(by: {
        $0.1 != $1.1 ? $0.1 : $0.0.localizedStandardCompare($1.0) == .orderedAscending
      }) {
        rows.append([p, d, depth])
        if d && expanded.contains(p) { visit(p, depth + 1) }
      }
    }
    visit(root, 0)
    let old = reveal.isEmpty ? tree.item.str(0) : reveal
    tree.items = rows
    if let i = rows.firstIndex(where: { $0.str(0) == old }) { tree.pick(i) }
  }
  func treeCell(in table: NSTableView, row: Row) -> NSView {
    let cell =
      (table.makeView(withIdentifier: TreeRowCell.reuseID, owner: nil) as? TreeRowCell)
      ?? TreeRowCell(frame: .zero)
    let p = row.str(0)
    let dir = row[1] as! Bool
    cell.configure(
      path: p, dir: dir, depth: row.num(2), isOpen: expanded.contains(p),
      status: statuses[p] ?? "", zoom: tree.zoom, tableWidth: tree.table.bounds.width)
    return cell
  }
  func treeRow(_ row: Row) -> NSView {
    let cell = TreeRowCell(frame: .zero)
    let p = row.str(0)
    let dir = row[1] as! Bool
    cell.configure(
      path: p, dir: dir, depth: row.num(2), isOpen: expanded.contains(p),
      status: statuses[p] ?? "", zoom: tree.zoom, tableWidth: tree.table.bounds.width)
    return cell
  }
  @objc func treeClick() { clickTree(tree.table.clickedRow, repeated: false) }
  @objc func treeDoubleClick() { clickTree(tree.table.clickedRow, repeated: true) }
  func clickTree(_ i: Int, repeated: Bool) {
    guard tree.items.indices.contains(i) else { return }
    let clicked = tree.items[i].str(0)
    let folder = tree.items[i][1] as? Bool == true
    if !folder || !repeated { openTree(i) }
    if folder || !repeated {
      win.makeFirstResponder(tree.table)
      if tree.item.str(0) != clicked,
        let index = tree.items.firstIndex(where: { $0.str(0) == clicked })
      {
        tree.pick(index)
      }
    }
  }
  func openTree(_ i: Int) {
    guard tree.items.indices.contains(i) else { return }
    let r = tree.items[i]
    let p = r.str(0)
    if r[1] as! Bool {
      if !expanded.insert(p).inserted { expanded.remove(p) }
      rebuild(p)
      win.makeFirstResponder(tree.table)
    } else {
      openFile(p)
    }
  }
  @objc func treeRight(_ g: NSClickGestureRecognizer) {
    let pt = g.location(in: tree.table)
    let i = tree.table.row(at: pt)
    tree.pick(i)
    treeMenu(i).popUp(positioning: nil, at: pt, in: tree.table)
  }
  func treeMenu(_ i: Int) -> NSMenu {
    let p = i < 0 ? root : tree.items[i].str(0)
    let d = i < 0 || tree.items[i][1] as! Bool
    let folder = d ? p : p.dir
    func create(_ dir: Bool) {
      guard let n = ask(dir ? "New folder" : "New file"), valid(n) else { return }
      do {
        let dest = folder + "/" + n
        if dir {
          try fm.createDirectory(atPath: dest, withIntermediateDirectories: false)
        } else {
          try Data().write(to: dest.url, options: .withoutOverwriting)
        }
        expanded.insert(folder)
        rebuild(dest)
        if !dir { openFile(dest) }
      } catch { alert(error.localizedDescription) }
    }
    func valid(_ n: String) -> Bool { !n.isEmpty && !n.contains("/") && n != "." && n != ".." }
    var choices: [(String, () -> Void)] = [
      ("New File…", { create(false) }), ("New Folder…", { create(true) }),
    ]
    if i >= 0 {
      choices.append(
        (
          "Rename…",
          { [self] in
            guard let n = ask("Rename", p.name), valid(n), save() else { return }
            let dest = p.dir + "/" + n
            do {
              try fm.moveItem(atPath: p, toPath: dest)
              func mapped(_ q: String) -> String {
                q == p || q.hasPrefix(p + "/") ? dest + q.dropFirst(p.count) : q
              }
              annotated = Set(annotated.map(mapped))
              opened = opened.map(mapped)
              path = mapped(path)
              code.file = path
              layoutStatus()
              code.blame?.refresh(code)
              expanded = Set(expanded.map(mapped))
              rebuild(dest)
              tabBar()
              if large { startIndex() }
            } catch { alert(error.localizedDescription) }
          }
        ))
      choices.append(
        (
          "Move to Trash…",
          { [self] in
            guard alert("Move \(p.name) to Trash?", ["Cancel", "Move to Trash"]) == 1, save() else {
              return
            }
            do {
              try fm.trashItem(at: p.url, resultingItemURL: nil)
              opened.removeAll { $0 == p || $0.hasPrefix(p + "/") }
              if path == p || path.hasPrefix(p + "/") {
                welcome()
                if let last = opened.last { openFile(last) }
              }
              tabBar()
              rebuild()
            } catch { alert(error.localizedDescription) }
          }
        ))
    }
    if !d {
      choices.append(
        (
          "Show Diff   ⌘D",
          {
            if !self.repo.isEmpty && self.save() {
              self.diff([p.rel(self.repo)], 0, "HEAD", "local")
            }
          }
        ))
      choices.append(
        (
          "File History   ⌥H",
          {
            self.history = p.rel(self.repo)
            self.setMode("History")
          }
        ))
    }
    choices += [
      ("Copy Path", { copyText(p) }), ("Copy Relative Path", { copyText(p.rel(self.root)) }),
      ("Reveal in Finder", { NSWorkspace.shared.activateFileViewerSelecting([p.url]) }),
      (
        "Open in Terminal",
        {
          NSWorkspace.shared.open(
            [folder.url], withApplicationAt: "/System/Applications/Utilities/Terminal.app".url,
            configuration: .init())
        }
      ), ("Refresh", { self.rebuild() }),
      (
        hidden ? "Hide build and metadata folders" : "Show all folders",
        {
          self.hidden.toggle()
          self.rebuild()
        }
      ),
    ]
    return makeActionMenu(choices)
  }
  func remember() {
    guard !path.isEmpty else { return }
    if large { pageOffsets[path] = pendingPosition?.line ?? code.offset } else { pageOffsets[path] = nil }
    positions[path] = code.selectedRange()
    origins[path] = scroll.contentView.bounds.origin
  }
  func persist() {
    remember()
    app.layouts.save(win, id: prefs, panels: panelSizes)
    if let f = finder { app.layouts.save(f.win, id: f.layoutID) }
    UserDefaults.standard.set(
      [
        "dirs": Array(expanded),
        "tabs": opened, "active": path, "pages": pageOffsets,
        "tree": showTree, "changes": showChanges, "git": showGit,
        "mode": mode,
        "hidden": hidden, "history": history,
        "positions": positions.mapValues { $0.location },
        "origins": origins.mapValues { NSStringFromPoint($0) },
      ] as Dict, forKey: prefs)
  }
  func closeTab(_ p: String) {
    if p == path && !save() { return }
    annotated.remove(p)
    opened.removeAll { $0 == p }
    if path == p {
      remember()
      cancelIndex()
      welcome()
      if let n = opened.last { openFile(n) }
    }
    tabBar()
  }
  func openFile(
    _ input: String, _ line: Int? = nil, _ col: Int = 0, _ length: Int = 0, force: Bool = false,
    track: Bool = true
  ) {
    let p = input.physicalPath
    if p == path && !force {
      if let n = line { if large { page(n) } else { code.jump(n, col, length) } }
      win.makeFirstResponder(code)
      return
    }
    guard save() else { return }
    guard let st = fileStat(p), st.isRegular else {
      statusMessage("Unable to open " + p)
      return
    }
    let initialStamp = st.stamp
    let big = st.size > 8_388_608
    var text = ""
    if !big {
      do {
        let data = try Data(contentsOf: p.url)
        let binary = data.withUnsafeBytes { bytes in
          !bytes.isEmpty && memchr(bytes.baseAddress!, 0, bytes.count) != nil
        }
        guard !binary, let t = String(data: data, encoding: .utf8) else {
          statusMessage("Binary or non-UTF-8 file")
          return
        }
        text = t
      } catch {
        alert(error.localizedDescription)
        return
      }
    }
    remember()
    cancelIndex()
    if track && !path.isEmpty && path != p {
      back.append(path)
      forward = []
    }
    if !opened.contains(p) { opened.append(p) }
    recent.removeAll { $0 == p }
    recent.insert(p, at: 0)
    if recent.count > 100 { recent.removeSubrange(100...) }
    if positions.count > 400 {
      let keep = Set(opened)
      positions = positions.filter { keep.contains($0.key) }
    }
    if origins.count > 400 {
      let keep = Set(opened)
      origins = origins.filter { keep.contains($0.key) }
    }
    path = p
    code.file = p
    saved = initialStamp
    large = big
    dirty = false
    following = false
    loading = false
    updateTimer()
    code.isEditable = !big
    code.allowsUndo = !big
    code.offset = 0
    code.markers = []
    code.undoManager?.removeAllActions()
    code.undoManager?.levelsOfUndo = 100
    win.title = p.name + "   —   " + root.name
    win.isDocumentEdited = false
    if code.blame != nil { code.showBlame(false) }
    code.load(text, colorizeNow: false)
    if !big && annotated.contains(p) { code.showBlame(true) }
    if big {
      scroll.contentView.scroll(to: .zero)
      startIndex()
    } else if let n = line {
      code.jump(n, col, length)
      markers()
    } else {
      let targetOrigin: NSPoint
      if let sel = positions[p], NSMaxRange(sel) <= code.body.length {
        code.setSelectedRange(sel)
        targetOrigin = origins[p] ?? .zero
      } else {
        targetOrigin = .zero
      }
      scroll.contentView.scroll(to: targetOrigin)
      code.colorize()
      markers()
    }
    if let visible = tree.items.firstIndex(where: { $0.str(0) == p }) {
      tree.pick(visible)
    } else if p.hasPrefix(root + "/") {
      var dir = p.dir
      while dir != root && dir != "/" && !dir.isEmpty {
        expanded.insert(dir)
        dir = dir.dir
      }
      rebuild(p)
    }
    tabBar()
    layout()
    info()
    win.makeFirstResponder(code)
    scheduleReclaim()
  }
  func markers() {
    guard !repo.isEmpty, !path.isEmpty, !large, path.hasPrefix(repo + "/") else { return }
    let p = path
    work("markers", ["p": repo, "file": p.rel(repo)]) { [weak self] r in
      guard let s = self, p == s.path else { return }
      s.code.markers = Set(r.row.compactMap { $0 as? Int })
      s.code.needsDisplay = true
    }
  }
  private func updateActiveTabDirty() {
    for case let tab as EditorTab in tabView.subviews where tab.toolTip == path {
      tab.setDirty(dirty)
      break
    }
  }
  func textDidChange(_ notification: Notification) {
    code.blame?.refresh(code, delayed: true)
    if !dirty {
      dirty = true
      win.isDocumentEdited = true
      updateActiveTabDirty()
    }
    info()
  }
  func textViewDidChangeSelection(_ notification: Notification) {
    if code.isEditable && code.body.length >= code.selectedRange().location { code.occurrences() }
    info()
  }
  func info() {
    if !footer.isHidden { statusMessage("") }
    guard !path.isEmpty else { return }
    let caret = code.caretPosition.display
    if position.stringValue != caret { position.stringValue = caret }
    if large {
      ensureLargeViews()
      slider.doubleValue = Double(code.offset) / Double(max(1, lines - 1))
      let summary = (loading ? "Indexing" : "Read-only") + " · \(lines)"
      if pageSummary.stringValue != summary { pageSummary.stringValue = summary }
    }
  }
  @discardableResult func save() -> Bool {
    guard dirty, !large, !path.isEmpty else { return true }
    if saved != stamp(path) {
      let choice = alert(
        "\(path.name) changed on disk. Keep your edits or reload the disk version?",
        ["Cancel", "Overwrite Disk", "Reload"])
      if choice == 0 { return false }
      if choice == 2 {
        dirty = false
        openFile(path, force: true)
        return true
      }
    }
    do {
      try Data(code.string.utf8).write(to: path.url, options: .atomic)
      saved = stamp(path)
      dirty = false
      win.isDocumentEdited = false
      updateActiveTabDirty()
      markers()
      refreshGit()
      return true
    } catch {
      alert(error.localizedDescription)
      return false
    }
  }
  func windowDidResignKey(_ notification: Notification) {
    code.blame?.dismiss()
    tabView.subviews.forEach { $0.needsDisplay = true }
    if NSApp.modalWindow == nil && !closeRequested && dirty {
      DispatchQueue.main.async { [weak self] in
        if let s = self, !s.win.isKeyWindow && NSApp.modalWindow == nil { s.save() }
        reclaimMemory()
      }
    } else if !closeRequested {
      DispatchQueue.main.async { reclaimMemory() }
    }
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool { !committing && save() }
  func windowWillClose(_ notification: Notification) {
    closeRequested = true
    gitToken += 1
    if gitViewsLoaded { call("ticket", ["ticket": logFilters.ticket, "gen": -1]) }
    code.blame?.detach()
    stopWatcher()
    timer?.invalidate()
    timer = nil
    difference?.win.close()
    finder?.win.close()
    persist()
    cancelIndex()
    app.projects.removeAll { $0 === self }
    if !app.quitting { app.recordWindows() }
    DispatchQueue.main.async { reclaimMemory() }
  }
  func onFileSystemChange() {
    if NSApp.modalWindow != nil || branchBusy || closeRequested { return }
    if showGit || win.isKeyWindow { refreshGit() }
    difference?.poll()
    checkDiskChange()
  }
  func checkDiskChange() {
    guard !path.isEmpty, !dirty, let st = fileStat(path), st.stamp != saved else { return }
    if large && st.size > (Int(saved.split(separator: "-").dropFirst().first ?? "") ?? 0) {
      saved = st.stamp
      loading = true
      updateTimer()
      call("index", ["p": path, "id": id])
    } else {
      let old = win.firstResponder
      openFile(path, force: true)
      win.makeFirstResponder(old)
    }
  }
  func poll() {
    if NSApp.modalWindow != nil || branchBusy { return }
    if showGit || win.isKeyWindow { refreshGit() }
    difference?.poll()
    checkDiskChange()
    if large && loading { progress() }
  }
  func cancelIndex() {
    pageToken += 1
    if !id.isEmpty {
      call("drop", ["id": id])
      call("ticket", ["ticket": id, "gen": -1])
      id = ""
    }
  }
  func startIndex() {
    cancelIndex()
    id = UUID().uuidString
    lines = 1
    loading = true
    updateTimer()
    searchQuery = ""
    lastMatch = -1
    nextByte = 0
    firstByte = 0
    matchOffset = 0
    pendingPosition = pageOffsets[path].map { LinePosition(line: $0, column: 0) }
    call("index", ["p": path, "id": id])
    page(0)
    progress()
  }
  func progress() {
    let r = call("progress", ["id": id, "p": path])
    if !r.error.isEmpty {
      statusMessage(r.error)
      loading = false
      updateTimer()
      return
    }
    lines = r.row.num(0)
    loading = r.row[2] as? Bool ?? false
    updateTimer()
    info()
    if let target = pendingPosition, target.line < lines || !loading {
      pendingPosition = nil
      page(target.line, column: target.column)
    } else if following {
      page(lines - 32)
    }
  }
  @objc func scrub() {
    following = false
    updateTimer()
    page(Int(slider.doubleValue * Double(max(0, lines - 1))))
  }
  func page(_ n: Int, column: Int = 0, find: String = "", byte: Int = 0) {
    pageToken += 1
    let token = pageToken
    let requested = min(max(0, n), max(0, lines - 1))
    work("page", ["p": path, "id": id, "line": requested, "byte": byte]) { [weak self] r in
      guard let s = self, s.pageToken == token else { return }
      if !r.error.isEmpty {
        s.statusMessage(r.error)
        return
      }
      s.nextByte = r.row.num(4)
      s.firstByte = byte
      s.code.offset = r.row.num(0)
      s.code.load(r.row.str(2), colorizeNow: false)
      s.scroll.contentView.scroll(to: .zero)
      s.code.goTo(LinePosition(line: 0, column: column))
      if !find.isEmpty {
        let match = s.code.body.range(
          of: find, options: .backwards,
          range: NSRange(location: 0, length: min(s.code.body.length, s.matchOffset - byte)))
        if match.location != NSNotFound {
          s.code.setSelectedRange(match)
          s.code.scrollRangeToVisible(match)
        }
      }
      s.info()
      s.layout()
    }
  }
  func advancePage(_ n: Int) {
    following = false
    if n > 0 && nextByte > 0 {
      page(code.offset + code.starts.count - 1, byte: nextByte)
    } else if n < 0 && firstByte > 0 && code.starts.count <= 2 {
      page(code.offset, byte: max(0, firstByte - 262144))
    } else {
      page(code.offset + n)
    }
  }
  func seek(_ prompt: Bool) {
    if prompt {
      guard let t = ask("Find literal text in file", searchQuery), !t.isEmpty else { return }
      searchQuery = t
      lastMatch = code.offset
      matchOffset = firstByte
    }
    guard !searchQuery.isEmpty else { return }
    let current = id
    statusMessage("Searching…")
    seekGeneration += 1
    let gen = seekGeneration
    call("ticket", ["ticket": id, "gen": gen])
    work(
      "seek",
      [
        "id": id, "p": path, "line": max(0, lastMatch), "q": searchQuery, "ticket": id, "gen": gen,
        "from": matchOffset,
      ]
    ) { [weak self] r in
      guard let s = self, s.id == current, s.seekGeneration == gen else { return }
      if !r.error.isEmpty {
        s.statusMessage(r.error)
        s.lastMatch = -1
        s.matchOffset = 0
        return
      }
      s.lastMatch = r.row.num(0)
      s.progress()
      s.lines = max(s.lines, s.lastMatch + 1)
      s.matchOffset = r.row.num(1) + s.searchQuery.utf8.count
      s.page(s.lastMatch, find: s.searchQuery, byte: max(r.row.num(2), r.row.num(1) - 200))
    }
  }
}
