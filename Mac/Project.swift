import Cocoa
import CoreServices

private final class FSWatchBox {
  weak var project: Project?
  var pending: DispatchWorkItem?
  init(_ project: Project) { self.project = project }
}

final class Project: NSObject, NSWindowDelegate, NSTextViewDelegate {
  private static let fsQueue = DispatchQueue(label: "pe.fsevents", qos: .utility)
  private var fsStream: FSEventStreamRef?
  private(set) var gitViewsLoaded = false
  private(set) var largeViewsLoaded = false
  private var pendingCommitMessage: String?

  let root: String, win: NSWindow, view = Surface(), tree = List(.explorer),
    tabs = TabScrollView(), tabView = Surface(), footer = label(),
    statusBar = Surface(), position = label(), encoding = label("UTF-8"), heading = Surface(),
    underline = NSView(), divider = Handle()
  lazy var log = List(.gitLog)
  lazy var files = CommitFiles()
  lazy var bar = Surface()
  lazy var pageSummary = label("", ink)
  lazy var detail = NSTextView()
  lazy var messagePane = NSScrollView()
  lazy var logFilters = LogFilters(frame: .zero)
  lazy var filter = NSSearchField()
  lazy var filterHint = label("⌥⌘L", ink)
  lazy var horizontal = Handle()
  lazy var slider = NSSlider()
  var messageZoom = PaneZoom(.commitMessage)
  private(set) var changesPanel: Changes?
  var branchMenu: BranchMenu?
  var branchBusy = false
  var committing: Bool { branchBusy || changesPanel?.committing == true }
  var changes: Changes {
    if let panel = changesPanel { return panel }
    let panel = Changes(frame: .zero)
    changesPanel = panel
    panel.project = self
    view.addSubview(panel, positioned: .below, relativeTo: divider)
    panel.reload()
    return panel
  }
  var toolbarZoom = PaneZoom(.gitToolbar)
  var tabZoom = PaneZoom(.tabs)
  var repo = "", path = "", opened = [String](), expanded = Set<String>(), hidden = false,
    showChanges = false, side: CGFloat = 295, bottom: CGFloat = 240, showGit = false,
    showTree = true
  var statuses = [String: String](), all = Rows(), local = Rows(), mode = "Log", history = "",
    commit = "", parent = "", limit = 250, busy = false, revision = "", gitToken = 0
  var annotated = Set<String>()
  var code: Code, scroll: NSScrollView
  var nextByte = 0, firstByte = 0, seekGeneration = 0, matchOffset = 0, pendingLine: Int?
  var saved = "", dirty = false, large = false, id = "", lines = 1, following = false,
    loading = false, pageToken = 0, searchQuery = "", lastMatch = -1
  var positions = [String: NSRange](), origins = [String: NSPoint](), back = [String](),
    forward = [String](), recent = [String]()
  var difference: Difference?, finder: Finder?, timer: Timer?, closeRequested = false
  let updateButton = Button("Update PE") { app.updates.install() }
  lazy var tail = Button("Follow") { [weak self] in
    guard let s = self else { return }
    s.following.toggle()
    if s.following { s.page(max(0, s.lines - 32)) }
    s.updateTimer()
    s.layout()
  }
  lazy var git = Button("") { [weak self] in self?.showBranches() }
  let show = BreadcrumbButton(frame: .zero)
  lazy var more: Button = Button("•••") { [weak self] in
    guard let s = self else { return }
    s.treeMenu(-1).popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: s.more)
  }
  lazy var logButton = Button("Log") { [weak self] in self?.setMode("Log") }
  lazy var projectButton = Button("Project") { [weak self] in self?.focusTree() }
  lazy var changesButton = Button("Changes") { [weak self] in self?.focusChanges() }
  lazy var historyButton = Button("File History") { [weak self] in self?.fileHistory() }
  lazy var hideGit = Button("−") { [weak self] in self?.toggleGit() }
  lazy var loadMore = Button("More…") { [weak self] in
    guard let s = self else { return }
    s.limit += 250
    s.getLog()
  }
  var restoreAfterFullScreen = false
  var prefs: String { (standalone ? "standalone." : "project.") + root }
  var pageOffsets = [String: Int]()
  let standalone: Bool
  deinit {
    timer?.invalidate()
    stopWatcher()
  }
  init(_ p: String, standalone: Bool = false) {
    self.standalone = standalone
    root = p.physicalPath
    win = makeWindow(p.name, 1280, 835)
    (scroll, code) = Code.make(true)
    super.init()
    win.minSize = NSSize(width: 800, height: 510)
    win.delegate = self
    win.contentView = view
    if standalone { showTree = false }
    view.fillColor = edge
    view.add(tree, heading, scroll, tabs, updateButton, statusBar, divider)
    setupStatus()
    heading.fillColor = chrome
    heading.add(projectButton, changesButton, more, underline)
    underline.bg(accent)
    projectButton.toolTip = "Project  ⌘1"
    changesButton.toolTip = "Local Changes  ⌃9"
    updateButton.image = symbolImage("arrow.down.circle", pointSize: 13)
    updateButton.imagePosition = .imageLeading
    updateButton.contentTintColor = srgbWhite
    updateButton.bg(C(0x285fae))
    updateButton.toolTip = "Download, verify and restart PE"
    tabs.documentView = tabView
    tabs.backgroundColor = EditorTab.strip
    tabView.fillColor = EditorTab.strip
    tabs.hasHorizontalScroller = false
    tabs.drawsBackground = true
    view.resize = { [weak self] in self?.layout() }
    divider.move = { [weak self] p in
      self?.side = max(150, p.x)
      self?.layout()
      self?.scheduleLayout()
    }
    code.delegate = self
    code.pageMove = { [weak self] n in
      guard let s = self, s.large else { return }
      s.advancePage(n)
    }
    tree.render = { [weak self] _, r in self?.treeRow(r) ?? NSView() }
    tree.reuse = { [weak self] table, _, r in self?.treeCell(in: table, row: r) ?? NSView() }
    tree.open = { [weak self] i in self?.openTree(i) }
    tree.table.action = #selector(treeClick)
    tree.table.target = self
    tree.table.doubleAction = #selector(treeDoubleClick)
    let right = NSClickGestureRecognizer(target: self, action: #selector(treeRight(_:)))
    right.buttonMask = 2
    tree.table.addGestureRecognizer(right)
    var active: String?
    win.isRestorable = false
    if let config = UserDefaults.standard.dictionary(forKey: prefs) {
      if app.layouts.value(prefs) == nil, let frame = config["frame"] as? String {
        win.setFrame(from: frame)
      }
      showTree = config["tree"] as? Bool ?? showTree
      showGit = config["git"] as? Bool ?? false
      mode = config["mode"] as? String ?? "Log"
      showChanges = config["changes"] as? Bool ?? false
      if mode == "Changes" {
        showChanges = showGit
        showTree = showTree || showGit
        showGit = false
        mode = "Log"
      }
      history = config["history"] as? String ?? ""
      hidden = config["hidden"] as? Bool ?? false
      pageOffsets = config["pages"] as? [String: Int] ?? [:]
      active = config["active"] as? String
      expanded = Set(config["dirs"] as? [String] ?? [])
      opened =
        standalone ? [] : (config["tabs"] as? [String] ?? []).filter { fm.fileExists(atPath: $0) }
      for (p, n) in config["positions"] as? [String: Int] ?? [:] {
        positions[p] = NSRange(location: n, length: 0)
      }
      for (p, n) in config["origins"] as? [String: String] ?? [:] {
        origins[p] = NSPointFromString(n)
      }
      side = config["side"] as? CGFloat ?? side
      bottom = config["bottom"] as? CGFloat ?? bottom
    }
    rebuild()
    restoreLayout(app.layouts)
    if let active, opened.contains(active) {
      openFile(active)
    } else if let last = opened.last {
      openFile(last)
    } else {
      welcome()
    }
    if !standalone {
      work("root", ["p": root]) { [weak self] r in
        guard let s = self, let p = r.value as? String else { return }
        s.repo = p
        if s.showGit {
          if s.mode == "History" && !s.path.isEmpty { s.history = s.path.rel(p) }
          s.getLog()
        }
        s.changesPanel?.reload()
        s.refreshGit()
        s.markers()
      }
      startWatcher()
    }
  }
  func ensureGitViews() {
    guard !gitViewsLoaded else { return }
    gitViewsLoaded = true
    view.add(bar, log, files, messagePane, horizontal, loadMore)
    logFilters.project = self
    bar.add(logButton, historyButton, filter, filterHint, logFilters, hideGit)
    bar.fillColor = chrome
    applyToolbarZoom()
    messagePane.backgroundColor = EditorTab.strip
    messagePane.hasVerticalScroller = true
    messagePane.autohidesScrollers = true
    messagePane.documentView = detail
    detail.backgroundColor = EditorTab.strip
    detail.isRichText = false
    detail.isEditable = false
    detail.isSelectable = true
    detail.isVerticallyResizable = true
    detail.autoresizingMask = [.width]
    detail.textContainer?.widthTracksTextView = true
    detail.textContainer?.lineFragmentPadding = 0
    detail.font = monoSysFont(messageZoom.size, .semibold)
    detail.textColor = ink
    filter.placeholderString = "Filter by message, author, branch or hash"
    filter.toolTip = "Filter Git commits (⌥⌘L)"
    filter.target = self
    filter.action = #selector(textFilterChanged)
    filter.sendsSearchStringImmediately = true
    horizontal.move = { [weak self] p in
      self?.bottom = max(140, p.y - 27)
      self?.layout()
      self?.scheduleLayout()
    }
    log.render = { [weak self] _, r in commitView(r, zoom: self?.log.zoom ?? PaneZoom(.gitLog)) }
    log.reuse = { [weak self] table, _, r in
      commitCell(in: table, row: r, zoom: self?.log.zoom ?? PaneZoom(.gitLog))
    }
    log.select = { [weak self] _ in self?.selectedCommit() }
    log.open = { [weak self] _ in self?.showDiff() }
    files.open = { [weak self] _ in
      if self?.files.selectedNode?.folder == false { self?.showDiff() }
    }
    for list in [log, files] {
      let click = NSClickGestureRecognizer(target: self, action: #selector(gitRight(_:)))
      click.buttonMask = 2
      list.table.addGestureRecognizer(click)
    }
    if let pending = pendingCommitMessage {
      pendingCommitMessage = nil
      setCommitMessage(pending)
    }
  }
  func ensureLargeViews() {
    guard !largeViewsLoaded else { return }
    largeViewsLoaded = true
    statusBar.add(slider, tail, pageSummary)
    slider.minValue = 0
    slider.maxValue = 1
    slider.target = self
    slider.action = #selector(scrub)
    pageSummary.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    pageSummary.alignment = .right
    pageSummary.toolTip = "Read-only · total lines"
  }
  func startWatcher() {
    guard !standalone, fsStream == nil else { return }
    let box = FSWatchBox(self)
    var context = FSEventStreamContext(
      version: 0,
      info: Unmanaged.passUnretained(box).toOpaque(),
      retain: { ptr in
        guard let ptr else { return nil }
        _ = Unmanaged<FSWatchBox>.fromOpaque(ptr).retain()
        return ptr
      },
      release: { ptr in
        guard let ptr else { return }
        Unmanaged<FSWatchBox>.fromOpaque(ptr).release()
      },
      copyDescription: nil
    )
    let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
      guard let info else { return }
      let box = Unmanaged<FSWatchBox>.fromOpaque(info).takeUnretainedValue()
      DispatchQueue.main.async { [box] in
        box.pending?.cancel()
        let item = DispatchWorkItem { [weak box] in
          box?.project?.onFileSystemChange()
        }
        box.pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
      }
    }
    let paths = [root] as CFArray
    let stream = withExtendedLifetime(box) {
      FSEventStreamCreate(
        nil, callback, &context, paths,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        0.4,
        FSEventStreamCreateFlags(
          kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
      )
    }
    guard let stream else { return }
    FSEventStreamSetDispatchQueue(stream, Self.fsQueue)
    FSEventStreamStart(stream)
    fsStream = stream
  }
  func stopWatcher() {
    guard let stream = fsStream else { return }
    fsStream = nil
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
  }
  func updateTimer() {
    let needed = (large && (loading || following)) || difference != nil
    if needed {
      if timer == nil {
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
          self?.poll()
        }
      }
    } else if let existing = timer {
      existing.invalidate()
      timer = nil
    }
  }
  func welcome() {
    if code.blame != nil { code.showBlame(false) }
    path = ""
    code.file = ""
    large = false
    dirty = false
    following = false
    loading = false
    updateTimer()
    code.isEditable = false
    code.load(
      "\n\n    PE\n\n    ⌘O       Go to class\n    ⌃⌘O     Go to file\n    ⇧⇧      Search everywhere\n    ⇧⌘F     Find in files\n    ⌘9      Git history\n    ⌃9      Local changes",
      colorizeNow: false
    )
    tabBar()
    layout()
    info()
  }
  func applyToolbarZoom() {
    let size = toolbarZoom.size + 1
    for button in [logButton, historyButton, hideGit] {
      button.font = uiFont(size, .medium)
    }
    filter.font = uiFont(size)
    filter.currentEditor()?.font = filter.font
    filterHint.font = uiFont(toolbarZoom.size)
    logFilters.setTextSize(size)
  }
  func layoutUpdateButton(available: Bool, updating: String?, w: CGFloat, h: CGFloat, header: CGFloat) -> CGFloat {
    updateButton.isHidden = !available && updating == nil
    let reserved: CGFloat = updateButton.isHidden ? 0 : (updating == nil ? 122 : 148)
    if !updateButton.isHidden {
      updateButton.title = updating ?? "Update PE"
      updateButton.isEnabled = updating == nil
      let height = min(28, header - 6)
      updateButton.place(w - reserved + 6, h - (header + height) / 2, reserved - 12, height)
    }
    return reserved
  }
  func layout() {
    let w = view.bounds.width
    let h = view.bounds.height
    let l: CGFloat = showTree ? min(max(showChanges ? 238 : 158, side), w - 370) : 0
    var rowHeight: CGFloat = 0
    var logWidth: CGFloat = 0
    var historyWidth: CGFloat = 0
    var searchX: CGFloat = 0
    var hintWidth: CGFloat = 0
    var available: CGFloat = 0
    var stacked = false
    var toolbar: CGFloat = 0
    let g: CGFloat
    if showGit {
      ensureGitViews()
      rowHeight = toolbarZoom.rowHeight + 20
      logWidth = ceil(logButton.intrinsicContentSize.width) + 32
      historyWidth = ceil(historyButton.intrinsicContentSize.width) + 32
      searchX = logWidth + historyWidth + 24
      hintWidth = ceil(filterHint.intrinsicContentSize.width) + 24
      available = w - searchX - hintWidth - 46
      stacked = available < logFilters.minimumWidth + max(140, toolbarZoom.size * 9)
      toolbar = rowHeight * (stacked ? 2 : 1)
      g = min(
        max(bottom, toolbar + 90),
        max(toolbar + 52, h - (showTree && showChanges ? 350 : 230)))
    } else {
      g = 0
    }
    let y = g + 31
    tree.isHidden = !showTree || showChanges
    changesPanel?.isHidden = !showTree || !showChanges
    heading.isHidden = !showTree
    more.isHidden = showChanges || l < 198
    divider.isHidden = !showTree
    let header = tabZoom.headerHeight
    tree.place(0, y, l, h - y - header - 1)
    if showTree && showChanges { changes.place(0, y, l, h - y - header - 1) }
    heading.place(0, h - header, l, header)
    let tabWidth = min(92, max(55, (l - (more.isHidden ? 16 : 56)) / 2))
    projectButton.place(4, 2, tabWidth, header - 4)
    changesButton.place(4 + tabWidth, 2, tabWidth, header - 4)
    changesButton.title = local.isEmpty || l < 225 ? "Changes" : "Changes  \(local.count)"
    projectButton.contentTintColor = showChanges ? muted : ink
    changesButton.contentTintColor = showChanges ? ink : muted
    underline.place(6 + (showChanges ? tabWidth : 0), 0, tabWidth - 4, 2)
    let grab = max(20, tree.table.rowHeight)
    divider.place(l - grab / 2, y, grab, h - y)
    more.place(l - grab / 2 - 38, (header - 27) / 2, 36, 27)
    let oldTabWidth = tabs.bounds.width
    let reserved = layoutUpdateButton(
      available: app.updates.available != nil,
      updating: app.updates.progress, w: w, h: h, header: header)
    tabs.place(l + 1, h - header, w - l - 1 - reserved, header)
    if oldTabWidth != tabs.bounds.width,
      let selected = tabView.subviews.first(where: { $0.toolTip == path })
    {
      tabView.scrollToVisible(selected.frame)
    }
    scroll.place(l + 1, y, w - l - 1, h - y - tabZoom.headerHeight - 1)
    if showGit {
      let m = w * 0.68
      for v in [bar, files, messagePane, horizontal, log, loadMore, filter, filterHint] as [NSView] {
        v.isHidden = false
      }
      bar.place(0, y - toolbar - 1, w, toolbar)
      let top = toolbar - rowHeight
      logButton.place(10, top + 6, logWidth, rowHeight - 12)
      historyButton.place(15 + logWidth, top + 6, historyWidth, rowHeight - 12)
      let searchWidth =
        stacked
        ? available : min(410 * (toolbarZoom.size + 1) / 14, available - logFilters.minimumWidth)
      filter.place(searchX, top + 7, searchWidth, rowHeight - 14)
      filter.placeholderString =
        searchWidth < 24 * (toolbarZoom.size + 1)
        ? "Text or hash" : "Filter by message, author, branch or hash"
      let filtersX = stacked ? 10 : filter.frame.maxX + hintWidth
      logFilters.place(filtersX, 0, w - filtersX - (stacked ? 10 : 46), rowHeight)
      logFilters.needsLayout = true
      let hintHeight = filterHint.intrinsicContentSize.height
      filterHint.place(
        filter.frame.maxX + 8, top + floor((rowHeight - hintHeight) / 2), hintWidth - 12,
        hintHeight)
      hideGit.place(w - 42, top + 6, 34, rowHeight - 12)
      horizontal.place(0, y - 3, w, 6)
      let content = max(0, g - toolbar - 1)
      let messageHeight = min(116, floor(content * 0.33))
      log.place(0, 30, m - 1, content)
      files.place(m, 31 + messageHeight, w - m, content - messageHeight - 1)
      messagePane.place(m, 30, w - m, messageHeight)
      let inset = min(14, floor(messageHeight * 0.15))
      detail.textContainerInset = NSSize(width: 14, height: inset)
      detail.minSize = messagePane.contentSize
      loadMore.place(m - 78, 32, 70, 23)
      for (b, n) in [(logButton, "Log"), (historyButton, "History")] {
        b.bg(mode == n ? C(0x3b5069) : chrome)
      }
    } else if gitViewsLoaded {
      for v in [bar, files, messagePane, horizontal, log, loadMore, filter, filterHint] as [NSView] {
        v.isHidden = true
      }
    }
    layoutStatus()
  }
  func tabBar() {
    var existing = [String: EditorTab]()
    for case let tab as EditorTab in tabView.subviews {
      if let key = tab.toolTip { existing[key] = tab }
    }
    var x: CGFloat = 0
    var selected: EditorTab?
    for file in opened {
      let tab = existing.removeValue(forKey: file) ?? EditorTab(file, in: self)
      if tab.superview == nil { tabView.addSubview(tab) }
      tab.configure(x: x, zoom: tabZoom, selected: file == path, dirty: file == path && dirty)
      if file == path { selected = tab }
      x = tab.frame.maxX
    }
    for tab in existing.values { tab.removeFromSuperview() }
    tabView.setFrameSize(NSSize(width: x, height: tabZoom.headerHeight))
    if let selected { tabView.scrollToVisible(selected.frame) }
  }
  func windowDidBecomeKey(_ notification: Notification) {
    tabView.subviews.forEach { $0.needsDisplay = true }
    if !standalone { refreshGit() }
    checkDiskChange()
  }
  func toggleTree() {
    showTree.toggle()
    if !showTree {
      changesPanel?.list.items = []
      scheduleReclaim()
    } else if showChanges {
      changesPanel?.reload()
    }
    layout()
    win.makeFirstResponder(showTree ? (showChanges ? changes.list.table : tree.table) : code)
  }
  var gitFocused: Bool {
    guard showGit, gitViewsLoaded, let focus = win.firstResponder else { return false }
    return focus === detail || focus === log.table || focus === files.table
      || focus === filter.currentEditor()
      || (focus as? NSView)?.isDescendant(of: bar) == true || focus === loadMore || focus === git
  }
  func focusFilter() {
    if !showGit { setMode("Log") }
    win.makeFirstResponder(filter)
    filter.selectText(nil)
  }
  func cycleGit(_ delta: Int) {
    let modes = path.isEmpty ? ["Log"] : ["Log", "History"]
    guard modes.count > 1 else { return }
    let i = modes.firstIndex(of: mode) ?? (delta > 0 ? -1 : 0)
    let next = modes[(i + delta + modes.count) % modes.count]
    if next == "History" { fileHistory() } else { setMode(next) }
  }
  func toggleGit() {
    showGit.toggle()
    layout()
    if showGit {
      setMode(mode)
    } else {
      gitToken += 1
      if gitViewsLoaded {
        call("ticket", ["ticket": logFilters.ticket, "gen": -1])
        all = []
        commit = ""
        parent = ""
        log.items = []
        files.load([])
        setCommitMessage("")
      }
      win.makeFirstResponder(code)
      DispatchQueue.main.async { reclaimMemory() }
    }
  }
  func fileHistory() {
    if !path.isEmpty {
      history = path.rel(repo)
      setMode("History")
    }
  }
  func revealCommit(_ hash: String) {
    if repo.isEmpty {
      let current = path
      work("root", ["p": current.dir]) { [weak self] r in
        guard let self, self.path == current, let root = r.value as? String, !root.isEmpty else {
          return
        }
        self.repo = root
        self.revealCommit(hash)
      }
      return
    }
    if gitViewsLoaded, mode == "Log", let index = log.items.firstIndex(where: { $0.str(0) == hash }) {
      showGit = true
      layout()
      log.pick(index)
      win.makeFirstResponder(log.table)
      return
    }
    // Try the normal log first so the selected row has its surrounding history.
    setMode("Log", selecting: hash)
  }
  func setMode(_ m: String, selecting hash: String? = nil) {
    showGit = true
    mode = m
    limit = 250
    layout()
    gitToken += 1
    files.load([])
    log.items = []
    all = []
    setCommitMessage(repo.isEmpty ? "No Git repository" : "Loading…")
    getLog(selecting: hash)
    win.makeFirstResponder(log.table)
  }
  private var statusStamp = ""
  func refreshGit() {
    guard !repo.isEmpty, !busy, !committing else { return }
    busy = true
    work("status", ["p": repo, "previousStatus": statusStamp]) { [weak self] r in
      guard let s = self else { return }
      s.busy = false
      if !r.error.isEmpty {
        s.changesPanel?.hint.stringValue = "Git error"
        s.changesPanel?.hint.toolTip = r.error
        s.setCommitMessage(r.error)
        return
      }
      guard !s.committing else { return }
      let newRevision = r.row.str(2)
      let changedFiles = s.statusStamp != r.row.str(3)
      let previousBranch = s.git.title
      s.setBranch(r.row.str(0))
      if changedFiles {
        let files = r.row.rows(1)
        s.statusStamp = r.row.str(3)
        s.local = files.filter { $0.str(1) != "!!" }
        s.statuses.removeAll(keepingCapacity: true)
        for row in files {
          let rel = row.str(0)
          let clean = rel.hasSuffix("/") ? String(rel.dropLast()) : rel
          s.statuses[s.repo + "/" + clean] = row.str(1)
        }
      }
      let changedHead = s.revision != newRevision || previousBranch != s.git.title
      if changedHead { s.changesPanel?.selected.removeAll() }
      if changedFiles || changedHead || s.changesPanel?.hint.toolTip != nil {
        s.changesPanel?.hint.toolTip = nil
        s.rebuild()
        if s.showTree && s.showChanges { s.changesPanel?.reload() }
        s.layout()
        scheduleReclaim()
      }
      if changedHead {
        if s.difference?.left == "HEAD" { s.difference?.refresh(true) }
        s.revision = newRevision
        s.code.blame?.refresh(s.code)
        if s.showGit { s.getLog() }
        s.markers()
      }
    }
  }
  func focusChanges() {
    showChanges = true
    showTree = true
    changes.reload()
    layout()
    win.makeFirstResponder(changes.list.table)
    refreshGit()
  }
  @objc func textFilterChanged() {
    logFilters.needsLayout = true
    limit = 250
    gitToken += 1
    let token = gitToken
    call("ticket", ["ticket": logFilters.ticket, "gen": token])
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
      guard let s = self, s.gitToken == token else { return }
      s.getLog()
    }
  }
  func reloadLogFilters() {
    limit = 250
    getLog()
    win.makeFirstResponder(log.table)
  }
  func getLog(selecting hash: String? = nil) {
    guard !repo.isEmpty else { return }
    gitToken += 1
    let token = gitToken
    var args = logFilters.args
    args["p"] = repo
    args["gen"] = token
    args["file"] = mode == "History" ? history : ""
    args["limit"] = limit
    args["q"] = filter.stringValue
    call("ticket", args)
    loadMore.isEnabled = false
    setCommitMessage("Filtering commits…")
    work("log", args) { [weak self] r in
      guard let s = self, s.gitToken == token else { return }
      if let hash, !r.rows.contains(where: { $0.str(0) == hash }) {
        s.logFilters.reset(reload: false)
        s.filter.stringValue = hash
        s.getLog()
        return
      }
      s.all = r.rows
      s.filtered(selecting: hash)
      s.loadMore.isEnabled = s.all.count >= s.limit
      if !r.error.isEmpty { s.setCommitMessage(r.error) }
    }
  }
  func filtered(selecting hash: String? = nil) {
    let old = hash ?? log.item.str(0)
    commit = ""
    files.load([])
    log.items = all
    log.pick(log.items.firstIndex { $0.str(0) == old } ?? 0)
    if commit.isEmpty && !log.item.isEmpty { selectedCommit() }
    if log.items.isEmpty {
      files.load([])
      setCommitMessage("No commits")
    }
  }
  func setCommitMessage(_ text: String) {
    guard gitViewsLoaded else {
      pendingCommitMessage = text
      return
    }
    detail.string = text
    detail.toolTip = nil
    detail.setSelectedRange(NSRange(location: 0, length: 0))
    detail.scroll(.zero)
  }
  func selectedCommit() {
    let row = log.item
    guard !row.isEmpty else { return }
    commit = row.str(0)
    parent = row.str(1)
    let id = commit
    setCommitMessage(row.str(2))
    detail.toolTip = commit + "\n" + row.str(2)
    if mode == "History" {
      files.load([[history, "M"]])
      return
    }
    let old = files.item.str(0)
    files.load([])
    work("files", ["p": repo, "rev": commit, "parent": parent]) { [weak self] r in
      guard let s = self, s.commit == id, s.mode == "Log" else { return }
      s.files.load(r.rows, selecting: old)
      if !r.error.isEmpty { s.setCommitMessage(r.error) }
    }
  }
  func showDiff() {
    if showChanges && win.firstResponder === changesPanel?.list.table {
      changes.diff()
      return
    }
    guard !repo.isEmpty, save() else { return }
    if !showGit || win.firstResponder === tree.table {
      let f = win.firstResponder === tree.table ? tree.item.str(0) : path
      if !f.isEmpty { diff([f.rel(repo)], 0, "HEAD", "local") }
      return
    }
    let paths = files.paths
    if win.firstResponder === files.table && files.toggleFolder() { return }
    guard !paths.isEmpty else { return }
    let index = paths.firstIndex(of: files.item.str(0)) ?? 0
    diff(
      paths, index, mode == "History" ? commit : parent,
      mode == "Log" ? commit : "local")
  }
  func diff(_ paths: [String], _ i: Int, _ left: String, _ right: String) {
    difference?.win.close()
    let old = win.firstResponder
    difference = Difference(repo, paths, i, left, right, frame: win.frame, ownerID: prefs)
    updateTimer()
    difference?.present()
    difference?.onClose = { [weak self, weak old] in
      self?.difference = nil
      self?.updateTimer()
      self?.win.makeKeyAndOrderFront(nil)
      self?.win.makeFirstResponder(old)
    }
  }
  @objc func gitRight(_ g: NSClickGestureRecognizer) {
    guard let t = g.view as? NSTableView else { return }
    let i = t.row(at: g.location(in: t))
    let list = t === log.table ? log : files
    guard i >= 0 else { return }
    list.pick(i)
    gitMenu(list).popUp(positioning: nil, at: g.location(in: t), in: t)
  }
  func gitMenu(_ list: List) -> NSMenu {
    let r = list.item
    if list === files && files.selectedNode?.folder == true {
      return makeActionMenu([("Expand or Collapse", { self.files.toggleFolder() })])
    }
    var choices: [(String, () -> Void)] = [("Show Diff   ⌘D", { self.showDiff() })]
    if list === log {
      choices += [
        ("Copy Commit Hash", { copyText(r.str(0)) }),
        (
          "Copy Branch or Ref",
          {
            copyText(
              r.str(5).components(separatedBy: ", ").first?.replacingOccurrences(
                of: "HEAD -> ", with: "") ?? "")
          }
        ),
      ]
    } else {
      choices += [
        ("Copy Relative Path", { copyText(r.str(0)) }),
        ("Copy Absolute Path", { copyText(self.repo + "/" + r.str(0)) }),
        ("Open File", { self.openFile(self.repo + "/" + r.str(0)) }),
      ]
    }
    return makeActionMenu(choices)
  }
}
