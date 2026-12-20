import Cocoa

func isFindAction(_ k: String) -> Bool { k == "$@a" || k == "@k" }

let actions = [
  ("Find Action", "$@a"), ("Focus Editor", "@2"), ("Filter Git Commits by Message", "~@l"),
  ("Go to Class", "@o"), ("Go to File", "^@o"), ("Recent Files", "@e"), ("Recent Projects", "$@o"),
  ("Find in Files", "$@f"), ("Replace in Files", "$@r"), ("Toggle Git Panel", "@9"),
  ("Local Changes", "^9"),
  ("File History", "~h"), ("Go to Line", "@l"), ("Toggle Soft Wrap", "~@w"),
  ("Toggle Project", "@1"), ("Show Diff", "diff"), ("Toggle Fold", "~@f"),
]
extension Project {
  func find(_ name: String) {
    if finder?.changing != true && save() {
      finder?.win.close()
      finder = Finder(self, name)
      finder?.present()
    }
  }
  func focusEditor() {
    win.makeFirstResponder(code)
    code.scrollRangeToVisible(code.selectedRange())
  }
  func handle(_ k: String) -> Bool {
    let focused = win.firstResponder
    if k == "@o" || k == "^@o" {
      if finder?.changing != true && save() {
        app.palette.show(self, win, tab: k == "@o" ? .classes : .files)
      }
      return true
    }
    if k == "@2" {
      focusEditor()
      return true
    }
    if isFindAction(k) {
      app.palette.show(self, win)
      return true
    }
    if k == "~@l" {
      focusFilter()
      return true
    }
    if k == "^9" {
      focusChanges()
      return true
    }
    if showChanges && focused === changes.list.table && changes.handle(k) { return true }
    if showChanges && focused === changes.message {
      if k == "esc" {
        win.makeFirstResponder(changes.list.table)
        return true
      }
      if k != "@1" && k != "@9" { return false }
    }
    if gitFocused {
      if k == "esc" {
        toggleGit()
        return true
      }
      if k == "@f" {
        focusFilter()
        return true
      }
      if focused === filter.currentEditor() {
        if ["enter", "down", "up"].contains(k) {
          win.makeFirstResponder(log.table)
          return true
        }
        return false
      }
      if focused === detail { return false }
      if k == "left" || k == "right" {
        if focused === files.table { files.navigate(k) } else { cycleGit(k == "left" ? -1 : 1) }
        return true
      }
      if k == "up" || k == "down" {
        let list = focused === files.table ? files : log
        win.makeFirstResponder(list.table)
        list.pick(max(0, list.index + (k == "up" ? -1 : 1)))
        return true
      }
    }
    if focused is NSTextView && focused !== code && !["esc", "@1", "@9"].contains(k) {
      return false
    }
    if focused === tree.table && navigateTree(k) { return true }
    switch k {
    case "@s": save()
    case "@w": if path.isEmpty { win.performClose(nil) } else { closeTab(path) }
    case "^q": win.performClose(nil)
    case "@1": if showTree && focused === tree.table { toggleTree() } else { focusTree() }
    case "@9": toggleGit()
    case "log": setMode("Log")
    case "duplicate": if code.isEditable { code.duplicate() }
    case "~h": fileHistory()
    case "diff": showDiff()
    case "@d": if focused === code { if code.isEditable { code.duplicate() } } else { showDiff() }
    case "@c" where gitViewsLoaded && focused === log.table: copyText(log.item.str(0))
    case "@c" where gitViewsLoaded && focused === files.table: copyText(files.item.str(0))
    case "@/" where code.isEditable: code.comment()
    case "~up": code.expand(false)
    case "~down": code.expand(true)
    case "@l":
      if let target = GoToLinePanel.prompt(at: code.caretPosition, over: win) {
        win.makeFirstResponder(code)
        if large {
          following = false
          pendingPosition = target
          progress()
          if pendingPosition != nil { statusMessage("Waiting for line \(target.line + 1)…") }
        } else {
          code.goTo(target)
        }
      }
    case "pgdown" where large: advancePage(32)
    case "pgup" where large: advancePage(-32)
    case "end" where large, "@down" where large: page(lines - 32)
    case "home" where large, "@up" where large: page(0)
    case "@e": find("Recent Files")
    case "$@o": find("Recent Projects")
    case "$@f": find("Find in Files")
    case "$@r": find("Replace in Files")
    case "shiftshift": find("Search Everywhere")
    case "~@w": code.setWrap(!code.wrap)
    case "~@f": code.toggleFold()
    case "@f", "@r", "@g", "$@g":
      if large {
        if k == "@f" || k == "@g" { seek(k == "@f") } else { NSSound.beep() }
        return true
      }
      win.makeFirstResponder(code)
      let item = NSMenuItem()
      item.tag =
        (k == "@f"
        ? NSTextFinder.Action.showFindInterface
        : k == "@r" ? .showReplaceInterface : k == "@g" ? .nextMatch : .previousMatch).rawValue
      code.performTextFinderAction(item)
    case "^tab", "^$tab":
      if let i = opened.firstIndex(of: path) {
        openFile(opened[(i + (k == "^tab" ? 1 : opened.count - 1)) % opened.count])
      }
    case "@[", "~@left":
      if let p = back.popLast() {
        forward.append(path)
        openFile(p, track: false)
      }
    case "@]", "~@right":
      if let p = forward.popLast() {
        back.append(path)
        openFile(p, track: false)
      }
    case "enter" where gitViewsLoaded && (focused === files.table || focused === log.table): showDiff()
    case "$esc": if showGit { toggleGit() } else if showTree { toggleTree() }
    case "esc":
      if scroll.isFindBarVisible {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.hideFindInterface.rawValue
        code.performTextFinderAction(item)
      } else if focused !== code {
        win.makeFirstResponder(code)
      } else {
        return false
      }
    default: return false
    }
    return true
  }
}
final class Application: NSObject, NSApplicationDelegate {
  let updates = Updates()
  lazy var layouts = WindowLayouts()
  var projects = [Project](), recent = UserDefaults.standard.stringArray(forKey: "recent") ?? [],
    shift: TimeInterval = 0
  var locations =
    UserDefaults.standard.stringArray(forKey: "locations") ?? UserDefaults.standard.stringArray(
      forKey: "recent") ?? []
  lazy var picker = Locations()
  private var searchWindow: ActionPalette?
  var visiblePalette: ActionPalette? { searchWindow?.win.isVisible == true ? searchWindow : nil }
  var palette: ActionPalette {
    if let searchWindow { return searchWindow }
    let search = ActionPalette()
    searchWindow = search
    return search
  }
  var quitting = false
  private var restartRequested = false

  @objc func restart() {
    guard !quitting else { return }
    if projects.contains(where: { $0.committing || $0.finder?.changing == true }) {
      alert("Wait for the Git operation or file replacement to finish before restarting PE.")
      return
    }
    restartRequested = true
    NSApp.terminate(nil)
    restartRequested = false
  }

  private func scheduleRestart(_ destination: URL) throws {
    // Launch Services can otherwise send the open event back to the exiting process.
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    helper.arguments = [
      "-c",
      """
      while kill -0 "$1" 2>/dev/null; do sleep 0.1; done
      exec /usr/bin/open "$2"
      """, "PE-restart", String(ProcessInfo.processInfo.processIdentifier), destination.path,
    ]
    helper.standardInput = FileHandle.nullDevice
    helper.standardOutput = FileHandle.nullDevice
    helper.standardError = FileHandle.nullDevice
    try helper.run()
  }

  private var keyMonitor: Any?
  deinit { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }
  var bindings = [String: String]()
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.appearance = NSAppearance(named: .darkAqua)
    let font =
      "/Applications/IntelliJ IDEA.app/Contents/jbr/Contents/Home/lib/fonts/JetBrainsMono-Regular.ttf"
    if fm.fileExists(atPath: font) {
      CTFontManagerRegisterFontsForURL(font.url as CFURL, .process, nil)
    }
    menus()
    updates.start()
    let support = NSHomeDirectory() + "/Library/Application Support/"
    let config = support + "PE/keybindings.json"
    if let d = fm.contents(atPath: config)
      ?? fm.contents(atPath: support + "DE/keybindings.json")
      ?? fm.contents(atPath: support + "dEdit/keybindings.json")
      ?? fm.contents(atPath: support + "Editor/keybindings.json"),
      let b = try? JSONDecoder().decode([String: String].self, from: d)
    {
      bindings = b
    }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) {
      [weak self] event in
      guard let s = self else { return event }
      if event.type == .keyDown && key(event) == "@q" {
        // A held key must never close the project behind the current window.
        if !event.isARepeat { s.closeWindow(nil) }
        return nil
      }
      guard NSApp.modalWindow == nil, let win = NSApp.keyWindow else { return event }
      var k = event.type == .keyDown ? key(event) : ""
      if event.type == .flagsChanged {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) != .shift {
          return event
        }
        if event.timestamp - s.shift > 0.36 {
          s.shift = event.timestamp
          return event
        }
        k = "shiftshift"
      }
      s.shift = 0
      k = s.bindings[k] ?? k
      if let palette = win.delegate as? ActionPalette {
        return palette.handle(k, code: event.keyCode) ? nil : event
      }
      if win.delegate is Locations { return s.picker.handle(k) ? nil : event }
      if let delta = zoomCommand(k, event.keyCode) {
        s.zoom(delta, in: win)
        return nil
      }
      for p in s.projects {
        if win === p.difference?.win || win === p.finder?.win {
          if k == "@o" || k == "^@o" {
            if p.finder?.changing != true && p.save() {
              s.palette.show(p, win, tab: k == "@o" ? .classes : .files)
            }
            return nil
          }
          if isFindAction(k) {
            s.palette.show(p, win)
            return nil
          }
          if k == "@2" {
            p.win.makeKeyAndOrderFront(nil)
            p.focusEditor()
            return nil
          }
        }
        if let d = p.difference, d.win === win { return d.handle(k) ? nil : event }
        if let f = p.finder, f.win === win { return f.handle(k) ? nil : event }
        if win === p.win { return p.handle(k) ? nil : event }
      }
      return event
    }
    NSApp.activate(ignoringOtherApps: true)
    if projects.isEmpty {
      let args = CommandLine.arguments.dropFirst().filter { $0.hasPrefix("/") || $0.hasPrefix(".") }
      if args.isEmpty { restoreSession() } else { for path in args { open(path) } }
      if projects.isEmpty { picker.show() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { reclaimMemory() }
  }
  func applicationDidChangeScreenParameters(_ notification: Notification) {
    layouts.displaysChanged(self)
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if projects.isEmpty {
      picker.show()
      return false
    }
    return true
  }
  func application(_ sender: NSApplication, open urls: [URL]) { for url in urls { open(url.path) } }
  func recordWindows() {
    let front = projects.first {
      $0.win.isKeyWindow || $0.difference?.win.isKeyWindow == true
        || $0.finder?.win.isKeyWindow == true
    }
    var ordered = projects.filter { $0 !== front }
    if let front { ordered.append(front) }
    let paths = ordered.flatMap { p -> [String] in
      p.standalone ? p.opened.filter { $0 != p.path } + (p.path.isEmpty ? [] : [p.path]) : [p.root]
    }
    UserDefaults.standard.set(paths, forKey: "windows")
  }
  func restoreSession() {
    let paths = UserDefaults.standard.stringArray(forKey: "windows") ?? []
    for path in paths { open(path, restoring: true) }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !quitting && !projects.contains(where: { $0.committing }) else {
      return .terminateCancel
    }
    quitting = true
    for p in projects {
      if !p.save() {
        quitting = false
        return .terminateCancel
      }
      p.persist()
    }
    recordWindows()
    visiblePalette?.saveLayout()
    if restartRequested {
      do {
        let destination = try updates.restartDestination()
        try updates.restart(at: destination) { try scheduleRestart(destination) }
      } catch {
        quitting = false
        alert("Could not restart PE. " + error.localizedDescription)
        return .terminateCancel
      }
    }
    return .terminateNow
  }
  @discardableResult func open(_ input: String, restoring: Bool = false) -> Bool {
    let p = input.physicalPath
    var directory: ObjCBool = false
    guard fm.fileExists(atPath: p, isDirectory: &directory) else { return false }
    let root = directory.boolValue ? p : p.dir
    let project =
      projects.first { $0.root == root && (!directory.boolValue || !$0.standalone) }
      ?? Project(root, standalone: !directory.boolValue)
    if !projects.contains(project) { projects.append(project) }
    if !restoring {
      if directory.boolValue {
        recent.removeAll { $0 == root }
        recent.insert(root, at: 0)
        recent = Array(recent.prefix(60))
        UserDefaults.standard.set(recent, forKey: "recent")
      }
      locations.removeAll { $0 == p }
      locations.insert(p, at: 0)
      locations = Array(locations.prefix(60))
      UserDefaults.standard.set(locations, forKey: "locations")
    }
    if NSApp.windows.contains(where: { $0.delegate is Locations && $0.isVisible }) {
      picker.win.close()
    }
    project.win.makeKeyAndOrderFront(nil)
    project.scheduleLayout()
    if !directory.boolValue { project.openFile(p) }
    if !restoring { recordWindows() }
    return true
  }
  @objc func recentLocations() { picker.show() }
  @objc func openProject() { if let p = choose() { open(p) } }
  @objc func openDocument() {
    if let p = choose(false) {
      if let current = projects.first(where: { $0.win.isKeyWindow }) {
        current.openFile(p)
      } else {
        open(p)
      }
    }
  }
  func zoom(_ by: Int, in window: NSWindow? = NSApp.keyWindow) {
    guard let window else { return }
    if let palette = window.delegate as? ActionPalette {
      palette.updateZoom(by)
      return
    }
    let focus = window.firstResponder
    for p in projects {
      if let menu = p.branchMenu,
        menu.view.window === window || (menu.popup.isShown && window === p.win)
      {
        menu.updateZoom(by)
        return
      }
      if let d = p.difference, window === d.win {
        // The comparison depends on both versions having identical line heights.
        d.syncing = true
        d.lhs.1.updateZoom(by)
        d.rhs.1.updateZoom(by)
        d.view.needsLayout = true
        d.syncing = false
        d.connectors.needsDisplay = true
        return
      }
      if let f = p.finder, window === f.win {
        if focus === f.preview.1 { f.preview.1.updateZoom(by) } else { f.results.updateZoom(by) }
        return
      }
      guard window === p.win else { continue }
      if p.showChanges && focus === p.changes.list.table {
        p.changes.list.updateZoom(by)
      } else if focus === p.tree.table {
        p.tree.updateZoom(by)
        p.layout()
      } else if p.gitViewsLoaded && focus === p.log.table {
        p.log.updateZoom(by)
      } else if p.showGit && p.gitViewsLoaded
        && (focus === p.filter.currentEditor() && focus != nil
          || (focus as? NSView)?.isDescendant(of: p.bar) == true)
      {
        p.toolbarZoom.adjust(by)
        p.applyToolbarZoom()
        p.layout()
      } else if p.gitViewsLoaded && focus === p.detail {
        p.messageZoom.adjust(by)
        p.detail.font = monoSysFont(p.messageZoom.size, .semibold)
        p.detail.scrollRangeToVisible(p.detail.selectedRange())
      } else if p.gitViewsLoaded && focus === p.files.table {
        p.files.updateZoom(by)
      } else {
        p.code.updateZoom(by)
      }
      return
    }
  }
  func shouldQuitOnCommandQ(_ window: NSWindow?) -> Bool {
    if projects.isEmpty { return true }
    guard let window else { return true }
    return projects.count == 1 && projects[0].win === window
  }
  @objc func closeWindow(_ sender: Any?) {
    if let panel = NSApp.modalWindow as? NSOpenPanel {
      panel.cancel(nil)
    } else if NSApp.modalWindow == nil {
      let window = NSApp.keyWindow ?? NSApp.mainWindow
      if shouldQuitOnCommandQ(window) {
        NSApp.terminate(sender)
      } else {
        window?.performClose(sender)
      }
    }
  }
  func menus() {
    let main = NSMenu()
    NSApp.mainMenu = main
    func group(_ n: String) -> NSMenu {
      let i = NSMenuItem()
      let m = NSMenu(title: n)
      main.addItem(i)
      i.submenu = m
      return m
    }
    let appMenu = group("PE")
    appMenu.addItem(
      withTitle: "About PE", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
      keyEquivalent: "")
    updates.addMenu(to: appMenu)
    appMenu.addItem(.separator())
    appMenu.addItem(
      withTitle: "Hide PE", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    appMenu.addItem(
      withTitle: "Restart PE", action: #selector(restart), keyEquivalent: ""
    ).target = self
    appMenu.addItem(
      withTitle: "Quit PE", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""
    ).target = NSApp
    let file = group("File")
    file.addItem(withTitle: "Open…", action: #selector(openDocument), keyEquivalent: "")
      .target = self
    let openFolder = file.addItem(
      withTitle: "Open Project…", action: #selector(openProject), keyEquivalent: "o")
    openFolder.target = self
    openFolder.keyEquivalentModifierMask = [.option, .command]
    file.addItem(
      withTitle: "Recent Locations…", action: #selector(recentLocations), keyEquivalent: ""
    ).target = self
    file.addItem(.separator())
    file.addItem(
      withTitle: "Close Window or Quit", action: #selector(closeWindow(_:)), keyEquivalent: "q"
    )
    .target = self
    let edit = group("Edit")
    for (n, sel, k) in [
      ("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
      ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
    ] { edit.addItem(withTitle: n, action: NSSelectorFromString(sel), keyEquivalent: k) }
    let view = group("View")
    for (name, delta, key) in [
      ("Larger Text", 1, "+"), ("Smaller Text", -1, "-"), ("Actual Size", 0, "0"),
    ] {
      let item = Action(name) { [weak self] in self?.zoom(delta) }
      item.keyEquivalent = key
      view.addItem(item)
    }
    let tabs = NSMenu(title: "Tab Text Size")
    let tabItem = NSMenuItem(title: tabs.title, action: nil, keyEquivalent: "")
    view.addItem(tabItem)
    tabItem.submenu = tabs
    for (name, delta) in [("Larger", 1), ("Smaller", -1), ("Actual Size", 0)] {
      tabs.addItem(
        Action(name) { [weak self] in
          guard let p = self?.projects.first(where: { $0.win === NSApp.keyWindow }) else { return }
          p.tabZoom.adjust(delta)
          p.layout()
          p.tabBar()
        })
    }
    let tools = group("Navigate")
    for (title, k) in actions + [
      ("Search Everywhere", "shiftshift"), ("Save", "@s"), ("Close Tab", "@w"),
      ("Close Project", "^q"), ("Git Log", "log"), ("Find", "@f"), ("Replace", "@r"),
      ("Find Next", "@g"), ("Find Previous", "$@g"), ("Duplicate Line or Selection", "duplicate"),
      ("Toggle Line Comment", "@/"), ("Expand Selection", "~up"), ("Shrink Selection", "~down"),
      ("Next Tab", "^tab"), ("Previous Tab", "^$tab"), ("Navigate Back", "@["),
      ("Navigate Forward", "@]"),
    ] {
      let hint = k.replacingOccurrences(of: "^", with: "⌃").replacingOccurrences(of: "~", with: "⌥")
        .replacingOccurrences(of: "$", with: "⇧").replacingOccurrences(of: "@", with: "⌘")
        .uppercased()
      let item = Action(
        isFindAction(k)
          ? title
          : title + "    "
            + (k == "diff" || k == "duplicate"
              ? "⌘D" : k == "log" ? "" : k == "shiftshift" ? "⇧⇧" : hint)
      ) {
        [weak self] in
        if let p = self?.projects.first(where: {
          $0.win.isKeyWindow || $0.finder?.win.isKeyWindow == true
            || $0.difference?.win.isKeyWindow == true
        }) {
          if isFindAction(k) {
            self?.palette.show(p, NSApp.keyWindow ?? p.win)
            return
          }
          if !p.win.isKeyWindow { p.win.makeKeyAndOrderFront(nil) }
          if p.win.firstResponder is NSTextView && p.win.firstResponder !== p.code && k != "~@l" {
            p.focusEditor()
          }
          _ = p.handle(k)
        }
      }
      if isFindAction(k) {
        item.keyEquivalent = "a"
        item.keyEquivalentModifierMask = [.command, .shift]
      }
      tools.addItem(item)
    }
    let windows = group("Window")
    NSApp.windowsMenu = windows
    windows.addItem(
      withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
  }
}
let app = Application()
