import Cocoa

let application = NSApplication.shared
application.setActivationPolicy(.prohibited)
autoreleasepool {
  let pos = LinePosition(line: 16, column: 30)
  precondition(LinePosition.parse("17:31", currentLine: 0) == pos)
  precondition(LinePosition.parse(" : 31 ", currentLine: 16) == pos)
  precondition(LinePosition.parse("17", currentLine: 0) == LinePosition(line: 16, column: 0))
  for invalid in ["", "0", "-1", "1:0", "17:", "1:2:3", "abc", ":"] {
    precondition(LinePosition.parse(invalid, currentLine: 16) == nil)
  }
  let panel = GoToLinePanel(pos)
  precondition(panel.field.stringValue == "17:31")
  panel.field.stringValue = "0"
  panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
  precondition(!panel.confirm.isEnabled)
  let (_, code) = Code.make(true)
  code.load("one\r\n🦀abc\n\nend")
  code.goTo(LinePosition(line: 0, column: Int.max))
  precondition(code.caretPosition.display == "1:4")
  code.goTo(LinePosition(line: 1, column: 1))
  precondition(code.caretPosition.display == "2:1")
  code.goTo(LinePosition(line: 1, column: 3))
  precondition(code.caretPosition.display == "2:4")
  code.goTo(LinePosition(line: 2, column: 8))
  precondition(code.caretPosition.display == "3:1")
  code.offset = 1_000_000
  code.goTo(LinePosition(line: 0, column: 2))
  precondition(code.caretPosition.display == "1000001:3")
  print("Go to Line:Column parsing, validation, Unicode, CRLF and paged offsets passed")
}
autoreleasepool {
  let (_, editor) = Code.make(true)
  editor.load("🦀\r\nabc\nlast")
  let storage = editor.textStorage!
  func replace(_ location: Int, _ length: Int, _ replacement: String) {
    storage.replaceCharacters(in: NSRange(location: location, length: length), with: replacement)
    let expected = [0] + storage.string.utf16.enumerated().compactMap { $0.element == 10 ? $0.offset + 1 : nil }
    precondition(editor.starts == expected)
  }
  replace(4, 4, "é\n😃\n")
  replace(0, 4, "")
  replace(storage.length, 0, "\n")
  replace(0, storage.length, "")
  replace(0, 0, "\n\nxyz")
  editor.load("🦀([x]+y)")
  precondition(editor.enclosing(4,4) == NSRange(location:3,length:3))
  precondition(editor.enclosing(4,7) == NSRange(location:2,length:7))
  editor.load("((x) + y)")
  precondition(editor.enclosing(2,5) == NSRange(location:0,length:9))
  editor.load(String(repeating:"(",count:2048) + String(repeating:"x",count:210000))
  precondition(editor.enclosing(2048,2048) == nil)
  editor.load("{" + String(repeating:" ",count:4000) + "}")
  precondition(editor.enclosing(2100,2100) == NSRange(location:0,length:4002))
}
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(
  at: root.appendingPathComponent("src/nested"), withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
for file in ["src/nested/a.rs", "src/main.swift", "README.md"] {
  try "let abc = 2".write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
}
do {
  let sample = root.appendingPathComponent("snapshot.rs")
  defer { try? fm.removeItem(at: sample) }
  for text in ["", "fn test() {}\n", "🦀\n"] {
    try text.write(to: sample, atomically: true, encoding: .utf8)
    let reply = call("diff", ["p": root.path, "file": sample.lastPathComponent,
                              "left": "local", "rev": "local"])
    precondition(reply.error.isEmpty && reply.row.count == 4)
    for side in [2, 3] {
      let pane = reply.row[side] as! Row
      precondition(pane.first as? String == text && pane.rows(1).isEmpty)
    }
  }
}
let p = Project(root.resolvingSymlinksInPath().path)
defer { p.timer?.invalidate() }
func navigate(_ key: String, _ name: String) {
  precondition(p.handle(key), "unhandled \(key)")
  precondition(p.win.firstResponder === p.tree.table)
  precondition(
    p.tree.item.str(0).name == name,
    "expected \(name) after \(key), saw \(p.tree.item) actual path \(p.path) rows \(p.tree.items)")
}
p.win.makeFirstResponder(p.code)
navigate("@1", "src")
navigate("up", "src")
navigate("right", "src")
navigate("right", "nested")
navigate("right", "nested")
navigate("right", "a.rs")
navigate("right", "a.rs")
navigate("down", "main.swift")
navigate("up", "a.rs")
navigate("left", "nested")
navigate("left", "nested")
navigate("left", "src")
navigate("left", "src")
navigate("down", "README.md")
navigate("down", "README.md")
p.clickTree(p.tree.index, repeated: false)
precondition(p.code.string == "let abc = 2")
navigate("up", "src")
navigate("enter", "src")
navigate("down", "nested")
navigate("down", "main.swift")
precondition(p.handle("enter") && p.win.firstResponder === p.code)
precondition(p.path.name == "main.swift", p.path)
precondition(!p.handle("left"))
navigate("@1", "main.swift")
p.clickTree(p.tree.index, repeated: true)
precondition(p.win.firstResponder === p.code)
for name in [
  "src", "scripts", "docs", "pom.xml", "Dockerfile", "sample.json", "config.yml", "script.sh",
  "a.rs", "a.ts", "a.md", ".gitignore",
] {
  let style = ExplorerIcon.style(
    name, folder: !name.contains(".") && name != "Dockerfile", expanded: false)
  precondition(
    NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil) != nil,
    "missing \(style.symbol)")
}
precondition(!p.win.isVisible)
print("Explorer navigation, focus, activation and icon checks passed")

let activeTab = p.tabView.subviews.first { $0.toolTip == p.path } as! EditorTab
let otherTab = p.tabView.subviews.first { $0.toolTip != p.path } as! EditorTab
let hover = NSEvent.mouseEvent(
  with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
  context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
precondition(!activeTab.close.isHidden)
otherTab.mouseEntered(with: hover)
precondition(!otherTab.close.isHidden)
otherTab.mouseExited(with: hover)
precondition(otherTab.close.isHidden)
p.tabBar()
precondition(activeTab.superview === p.tabView && otherTab.superview === p.tabView)
let closePoint = NSPoint(
  x: activeTab.frame.minX + activeTab.close.frame.midX, y: activeTab.close.frame.midY)
precondition(activeTab.hitTest(closePoint) === activeTab.close)
print("Tab reuse, active and hover close controls passed")
app.menus()
let quit = application.mainMenu!.items[0].submenu!.items.first {
  $0.action == #selector(NSApplication.terminate(_:))
}!
precondition(quit.title == "Quit PE" && quit.keyEquivalent.isEmpty)
let close = application.mainMenu!.items[1].submenu!.items.first {
  $0.action == #selector(Application.closeWindow(_:))
}!
precondition(close.keyEquivalent == "q" && close.keyEquivalentModifierMask == .command)
precondition(!p.handle("@q"), "Window shortcuts are handled by the application")
precondition(app.shouldQuitOnCommandQ(nil))
precondition(app.shouldQuitOnCommandQ(app.picker.win))
let projectMenu = application.mainMenu!.items[1].submenu!.items.first {
  $0.action == #selector(Application.openProject)
}!
precondition(
  projectMenu.keyEquivalent == "o" && projectMenu.keyEquivalentModifierMask == [.command, .option])
app.projects = [p]
precondition(app.shouldQuitOnCommandQ(p.win))
precondition(!app.shouldQuitOnCommandQ(app.picker.win))
p.code.string = "saved before quit"
p.dirty = true
precondition(app.applicationShouldTerminate(application) == .terminateNow)
let savedText = try String(contentsOfFile: p.path, encoding: .utf8)
precondition(savedText == "saved before quit" && !p.dirty)
UserDefaults.standard.removeObject(forKey: p.prefs)
UserDefaults.standard.removeObject(forKey: "windows")
print("Command-Q close-window binding and separate save-on-quit checks passed")

p.focusTree()
let selectedPath = p.tree.item.str(0)
let defaults = UserDefaults.standard
let previous = PaneZoom.Role.allCases.map {
  ("zoom." + $0.rawValue, defaults.object(forKey: "zoom." + $0.rawValue))
}
defer { for (key, value) in previous { defaults.set(value, forKey: key) } }
let originalCode = p.code.textSize
let originalTabs = p.tabZoom.size
let originalLog = p.log.table.rowHeight
let originalFiles = p.files.table.rowHeight
p.layout()
let frame = p.scroll.frame
func checkZoom(_ delta: Int, _ size: CGFloat) {
  app.zoom(delta, in: p.win)
  precondition(p.tree.zoom.size == size)
  precondition(p.win.firstResponder === p.tree.table)
  precondition(p.tree.item.str(0) == selectedPath)
  precondition(p.tree.table.rowHeight == ceil(size * 1.35) + 6)
  precondition(p.log.table.rowHeight == originalLog && p.files.table.rowHeight == originalFiles)
  precondition(p.code.textSize == originalCode && p.scroll.frame == frame)
  let cell = p.treeRow(p.tree.item)
  let name = cell.subviews.compactMap { $0 as? NSTextField }.first!
  precondition(name.font?.pointSize == size)
  precondition(name.frame.height >= name.intrinsicContentSize.height)
  let tab = p.tabView.subviews.compactMap { $0 as? Button }.first!
  precondition(p.tabZoom.size == originalTabs && tab.font?.pointSize == p.tabZoom.labelSize)
}
checkZoom(0, 13)
checkZoom(1, 14)
checkZoom(-1, 13)
checkZoom(12, 25)
precondition(PaneZoom(.explorer).size == 25)
p.win.makeFirstResponder(p.code)
app.zoom(0, in: p.win)
app.zoom(2, in: p.win)
precondition(p.code.textSize == 15 && p.tree.zoom.size == 25)
p.showGit = true
p.layout()
for list in [p.log, p.files] {
  precondition(p.win.makeFirstResponder(list.table))
  app.zoom(0, in: p.win)
  app.zoom(list === p.log ? 4 : 5, in: p.win)
}
precondition(p.log.zoom.size == 17 && p.files.zoom.size == 18)
p.setCommitMessage(String(repeating: "Add support for multiple displays ", count: 40))
precondition(p.win.makeFirstResponder(p.detail) && p.gitFocused)
let messageSelection = NSRange(location: 4, length: 7)
p.detail.setSelectedRange(messageSelection)
for (key, expected) in [("@0", 13), ("@+", 14), ("@-", 13), ("@+", 14)] {
  app.zoom(zoomCommand(key, 0)!, in: p.win)
  precondition(p.detail.font?.pointSize == CGFloat(expected))
  precondition(p.detail.selectedRange() == messageSelection)
  precondition(PaneZoom(.commitMessage).size == CGFloat(expected))
}
p.detail.layoutManager?.ensureLayout(for: p.detail.textContainer!)
precondition(p.detail.frame.height > p.messagePane.contentSize.height)
p.setCommitMessage("Next commit")
precondition(p.detail.font?.pointSize == 14 && p.detail.selectedRange().length == 0)
precondition(!p.handle("@c") && p.code.textSize == 15)
p.focusTree()
app.zoom(0, in: p.win)
precondition(
  p.tree.zoom.size == 13 && p.code.textSize == 15 && p.log.zoom.size == 17
    && p.files.zoom.size == 18)
print("Independent zoom, persistence, focus and reset checks passed")

p.layout()
for dx in [-9, 0, 9] {
  let point = NSPoint(x: p.tree.frame.maxX + CGFloat(dx), y: p.tree.frame.midY)
  precondition(p.view.hitTest(point) === p.divider, "divider hit area")
}
p.setMode("Log")
let filters = p.logFilters
p.layout()
p.view.layoutSubtreeIfNeeded()
precondition(filters.frame.maxX <= p.hideGit.frame.minX)
precondition(filters.branchButton.title.trimmingCharacters(in: .whitespaces) == "Branch")
filters.authors = ["a@example.com"]
filters.branches = ["HEAD"]
filters.paths = ["src"]
filters.since = Date(timeIntervalSince1970: 100)
filters.until = Date(timeIntervalSince1970: 200)
precondition(filters.args["until"] as? Int == 199 && filters.args["since"] as? Int == 100)
precondition(filters.args["paths"] as? [String] == ["src"])
let choices = LogChoices()
choices.loadView()
choices.options = [["HEAD", "Current branch"], ["refs/heads/topic", "topic"]]
choices.query.stringValue = "TOP"
choices.update()
choices.toggle()
precondition(choices.selected == ["refs/heads/topic"])
p.filter.stringValue = "find"
filters.reset()
precondition(
  filters.branches.isEmpty && filters.paths.isEmpty && filters.authors.isEmpty
    && filters.until == nil && p.filter.stringValue.isEmpty)
print("Git filter layout, search, selection, date bounds and reset passed")
p.all = [["aaa", "", "First"], ["bbb", "", "Second"]]
p.filtered()
precondition(p.handle("down") && p.log.index == 1)
precondition(p.handle("up") && p.log.index == 0)
p.local = [
  ["store/index.html", "M"], ["store/no/a.png", "D"], ["store/no/b.png", "D"], ["new.kt", "??"],
]
p.changes.reload()
precondition(
  p.handle("^9") && p.showChanges && p.mode == "Log" && p.showGit
    && p.win.firstResponder === p.changes.list.table)
let changes = p.changes
precondition(changes.paths.count == 4 && changes.selected.isEmpty && !changes.commit.isEnabled)
changes.list.pick(0)
precondition(p.handle(" ") && changes.selected.count == 3 && !changes.selected.contains("new.kt"))
changes.message.string = "Checked changes"
changes.updateButton()
precondition(changes.commit.isEnabled)
precondition(p.handle("left") && changes.list.items.count == 3)
precondition(p.handle("right") && changes.list.items.count == 8)
precondition(p.handle("down") && p.handle(" ") && changes.selected.isEmpty)
precondition(p.handle("esc") && !p.showChanges && p.showGit)
p.win.makeFirstResponder(p.log.table)
precondition(p.handle("right") && p.mode == "History")
precondition(p.handle("right") && p.mode == "Log")
precondition(p.handle("left") && p.mode == "History")
precondition(p.handle("@f") && p.gitFocused && p.filter.currentEditor() != nil)
let originalWindowSize = p.view.bounds.size
p.win.setContentSize(NSSize(width: 800, height: 600))
let filterEditor = p.filter.currentEditor()!
filterEditor.string = "search commits"
filterEditor.selectedRange = NSRange(location: 2, length: 3)
for (delta, size) in [(0,14), (1,15), (-1,14), (29,43), (0,14)] {
  app.zoom(delta, in: p.win)
  p.view.layoutSubtreeIfNeeded()
  precondition(p.filter.font?.pointSize == CGFloat(size) && filterEditor.font?.pointSize == CGFloat(size))
  precondition(filters.branchButton.font?.pointSize == CGFloat(size))
  precondition(filterEditor.selectedRange == NSRange(location: 2, length: 3))
  precondition(p.filter.currentEditor() === filterEditor && filterEditor.string == "search commits")
  precondition(!p.filter.frame.intersects(filters.frame) && p.filter.frame.width > 100)
  precondition(filters.clearButton.frame.maxX <= filters.bounds.width)
  precondition(p.log.zoom.size == 17 && p.files.zoom.size == 18 && p.code.textSize == 15)
  precondition(PaneZoom(.gitToolbar).size == CGFloat(size - 1))
}
p.filter.stringValue = ""
p.win.setContentSize(originalWindowSize)
p.layout()
precondition(!p.handle("left") && p.mode == "History")
precondition(p.handle("esc") && !p.showGit && p.win.firstResponder === p.code)
let caret = p.code.selectedRange()
precondition(p.handle("~@l") && p.mode == "Log" && !p.filterHint.isHidden)
precondition(p.handle("@2") && p.win.firstResponder === p.code && p.showGit)
precondition(p.code.selectedRange() == caret)
precondition(!p.handle("esc") && p.showGit)
let actionEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift,.command],
  timestamp: 0, windowNumber: p.win.windowNumber, context: nil, characters: "A",
  charactersIgnoringModifiers: "A", isARepeat: false, keyCode: 0)!
precondition(isFindAction(key(actionEvent)) && isFindAction("@k") && !isFindAction("@a"))
let findActionItem = application.mainMenu!.items.compactMap { $0.submenu?.item(withTitle: "Find Action") }.first!
precondition(findActionItem.keyEquivalent == "a" && findActionItem.keyEquivalentModifierMask == [.command,.shift])
let actionHistoryKey = "search.recentActions"
let oldHistory = defaults.object(forKey: actionHistoryKey)
defer { defaults.set(oldHistory, forKey: actionHistoryKey) }
defaults.removeObject(forKey: actionHistoryKey)
let actionSearch = app.palette
let restartItem = application.mainMenu!.items[0].submenu!.item(withTitle: "Restart PE")!
precondition(restartItem.action == #selector(Application.restart) && restartItem.target === app)
let previousRepo = p.repo
p.repo = p.root
actionSearch.prepare(p,p.win)
do {
  let sha = String(repeating: "a", count: 40)
  let latest = try PERelease(sha: sha, channel: .latest)
  precondition(latest.tag == "build-" + sha)
  precondition(PERelease.version(in: "PE 2026.12.5") == "2026.12.5")
  precondition(PERelease.version(in: "PE 2027.01.1234 (v1.0.0)") == "2027.01.1234")
  precondition(PERelease.version(in: "PE build b9ab5b03") == nil)
  precondition((try? PERelease(sha: "bad", channel: .latest)) == nil)
  precondition((try? PERelease(sha: sha, channel: .stable, stableTag: "v1.2.3")) != nil)
  precondition((try? PERelease(sha: sha, channel: .stable, stableTag: "other")) == nil)
  precondition(p.updateButton == nil)
  let gap = p.layoutUpdateButton(available: true, updating: nil, w: 800, h: 510, header: 32)
  let button = p.updateButton!
  precondition(button.isEnabled)
  precondition(button.frame.minX >= 800 - gap && button.frame.maxX <= 800)
  precondition(gap <= 90 && button.title == "Update")
  var spinner: CAShapeLayer?
  for stage in ["Downloading…", "Verifying…", "Restarting…"] {
    let slot = p.layoutUpdateButton(available: true, updating: stage, w: 800, h: 510, header: 32)
    button.layoutSubtreeIfNeeded()
    let indicator = button.spinner!
    precondition(indicator.superlayer === button.layer)
    if let spinner { precondition(spinner === indicator) }
    spinner = indicator
    precondition(!button.isEnabled && slot == 108)
    precondition(button.bounds.contains(indicator.frame))
    precondition(button.title == String(stage.dropLast()))
  }
  p.layout()
  precondition(p.updateButton == nil && button.superview == nil)
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: folder) }
  // The original checkout moved while the build was running.
  let missing = folder.appendingPathComponent("old/build/PE.app")
  let personal = folder.appendingPathComponent("Applications/PE.app")
  let shared = folder.appendingPathComponent("system")
  let executable = personal.appendingPathComponent("Contents/MacOS/PE")
  try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data().write(to: executable)
  try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
  let plist = personal.appendingPathComponent("Contents/Info.plist")
  func metadata(_ id: String) throws {
    try PropertyListSerialization.data(fromPropertyList: [
      "CFBundleIdentifier": id, "CFBundleExecutable": "PE", "PECommit": sha
    ], format: .xml, options: 0).write(to: plist)
  }
  try metadata("different.app")
  precondition((try? PEInstallation.resolve(launch: missing, current: sha, home: folder, system: shared)) == nil)
  try metadata("local.dpe.Editor")
  let target = try PEInstallation.resolve(launch: missing, current: sha, home: folder, system: shared)
  precondition(target.url.path == personal.path)
  try target.validate()
  precondition((try? PEInstallation.resolve(launch: missing, current: "changed", home: folder, system: shared)) == nil)
  let moved = folder.appendingPathComponent("moved.app")
  try fm.moveItem(at: personal, to: moved)
  try fm.createSymbolicLink(at: personal, withDestinationURL: moved)
  precondition(PEInstallation(personal) == nil)
  precondition((try? target.validate()) == nil)
  let installed = folder.appendingPathComponent("installed")
  let staged = folder.appendingPathComponent("staged")
  try fm.createDirectory(at: installed, withIntermediateDirectories: false)
  try fm.createDirectory(at: staged, withIntermediateDirectories: false)
  let original = installed.appendingPathComponent("old").path
  fm.createFile(atPath: original, contents: nil)
  try PERelease.swap(installed, staged)
  precondition(!fm.fileExists(atPath: original))
  try PERelease.swap(installed, staged)
  precondition(fm.fileExists(atPath: original))
  print("Update metadata, indicator and atomic replacement checks passed")
}
for q in ["check for updates", "Focus Text Filter", "git blame", "new branch", "filter by user", "git refresh", "⇧⌘A"] {
  actionSearch.query.stringValue = q
  actionSearch.update()
  precondition(!actionSearch.results.items.isEmpty, q)
}
actionSearch.query.stringValue = "open"
actionSearch.update()
actionSearch.results.pick(1)
let chosenAction = actionSearch.results.item.str(0)
let otherResultsSize = PaneZoom(.results).size
let actionEditorSize = p.code.textSize
precondition(actionSearch.win.makeFirstResponder(actionSearch.query))
let actionField = actionSearch.query.currentEditor()!
actionField.selectedRange = NSRange(location: 1, length: 2)
for (key, size) in [("@0",13), ("@+",14), ("@-",13), ("@-",12), ("$@=",13), ("@0",13)] {
  precondition(actionSearch.handle(key))
  let zoom = actionSearch.results.zoom
  precondition(zoom.size == CGFloat(size) && PaneZoom(.findAction).size == zoom.size)
  precondition(actionField.font?.pointSize == zoom.size + 2)
  precondition(actionField.selectedRange == NSRange(location:1,length:2) && actionField.string == "open")
  precondition(actionSearch.results.item.str(0) == chosenAction && !chosenAction.isEmpty)
  precondition(actionSearch.results.table.rowHeight == zoom.rowHeight)
  precondition(actionSearch.status.font?.pointSize == zoom.labelSize)
  precondition(p.code.textSize == actionEditorSize && PaneZoom(.results).size == otherResultsSize)
}
actionSearch.win.makeFirstResponder(nil)
do {
  let sample = root.appendingPathComponent("SearchExample.swift")
  try "class SearchExample {}\n".write(to:sample, atomically:true,encoding:.utf8)
  defer { try? fm.removeItem(at:sample) }
  let frame = actionSearch.win.frame
  weak var reused: Finder?
  actionSearch.query.stringValue = "SearchExample"
  for (shortcut, expected) in [("@o",ActionPalette.Tab.classes), ("tab",.files), ("$tab",.classes), ("^@o",.files)] {
    precondition(actionSearch.handle(shortcut) && actionSearch.tab == expected)
    let finder = actionSearch.finder!
    if shortcut == "@o" { reused = finder }
    precondition(reused === finder)
    precondition(finder.win === actionSearch.win && finder.win.frame == frame)
    precondition(!finder.view.isHidden && actionSearch.results.isHidden)
    precondition(finder.query.stringValue == "SearchExample")
    let deadline = Date().addingTimeInterval(4)
    while finder.results.items.isEmpty && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(finder.results.item.str(0).name == "SearchExample.swift", finder.status.stringValue)
    precondition(finder.preview.1.string.contains("class SearchExample"))
    precondition(finder.results.item.str(2) == (expected == .classes ? "SearchExample" : "SearchExample.swift"))
  }
  precondition(actionSearch.handle("$@a") && actionSearch.tab == .actions)
  precondition(actionSearch.query.stringValue == "SearchExample" && actionSearch.finder == nil)
  precondition(actionSearch.win.frame == frame && !actionSearch.results.isHidden)
}
let openFileItem = application.mainMenu!.items[1].submenu!.item(withTitle: "Open…")!
precondition(openFileItem.action == #selector(Application.openDocument) && openFileItem.target === app)
for (term, expected) in [("open", "Open…"), ("open file", "Open…"), ("open project", "Open Project…")] {
  actionSearch.query.stringValue = term
  actionSearch.update()
  precondition(actionSearch.results.item.str(0) == expected, term)
}
for term in ["res", "restart", "relaunch"] {
  actionSearch.query.stringValue = term
  actionSearch.update()
  precondition(actionSearch.results.item.str(0) == "Restart PE")
  for row in actionSearch.results.items {
    let cell = actionSearch.results.render!(0,row)
    cell.frame = NSRect(x:0,y:0,width:580,height:actionSearch.results.table.rowHeight)
    cell.layoutSubtreeIfNeeded()
    let title = cell.subviews.compactMap { $0 as? NSTextField }.first!
    precondition(title.frame.width > title.intrinsicContentSize.width + 5, title.stringValue)
  }
}
p.repo = previousRepo
let searchPanel = Finder(p,"Find in Files")
p.finder = searchPanel
actionSearch.prepare(p,searchPanel.win)
actionSearch.query.stringValue = "Match Case"
actionSearch.update()
precondition(actionSearch.results.item.str(2) == "OFF")
let actionRow = actionSearch.results.render!(0,actionSearch.results.item)
actionRow.frame = NSRect(x:0,y:0,width:620,height:actionSearch.results.table.rowHeight)
actionRow.layoutSubtreeIfNeeded()
let fields = actionRow.subviews.compactMap { $0 as? NSTextField }
precondition(fields.map { $0.stringValue } == ["Match Case", "OFF", "Find in Files"])
precondition(fields[0].frame.maxX < fields[1].frame.minX && fields[1].frame.maxX < fields[2].frame.minX)
actionSearch.owner = nil
precondition(actionSearch.handle("enter") && searchPanel.sensitive.state == .on)
do {
  let reopened = ActionPalette()
  reopened.prepare(p,searchPanel.win)
  precondition(reopened.results.item.str(0) == "Match Case")
  for name in ["Whole Words", "Match Case"] {
    reopened.query.stringValue = name
    reopened.update()
    reopened.owner = nil
    reopened.run()
    reopened.prepare(p,searchPanel.win)
    precondition(reopened.results.item.str(0) == name)
  }
  precondition(reopened.results.items[1].str(0) == "Whole Words")
  precondition(defaults.stringArray(forKey: actionHistoryKey)?.count == 2)
  defaults.set((1...10).map { "old-\($0)" }, forKey: actionHistoryKey)
  reopened.query.stringValue = "Match Case"
  reopened.update()
  reopened.owner = nil
  reopened.run()
  let savedHistory = defaults.stringArray(forKey: actionHistoryKey)!
  precondition(savedHistory.count == 10 && savedHistory.last == "old-9")
  reopened.prepare(p,searchPanel.win)
  reopened.query.stringValue = "open"
  reopened.update()
  precondition(reopened.results.item.str(0) == "Open…")
  reopened.query.stringValue = ""
  reopened.update()
  precondition(reopened.results.item.str(0) == "Match Case")
}
p.finder = nil
actionSearch.prepare(p, p.win)
for q in ["editor focus", "Message filter", "Tab Text Size", "New File", "undo", "git log"] {
  actionSearch.query.stringValue = q
  actionSearch.update()
  precondition(!actionSearch.results.items.isEmpty, q)
}
actionSearch.query.stringValue = "definitely absent"
actionSearch.update()
precondition(actionSearch.results.items.isEmpty)
actionSearch.query.stringValue = "show all folders"
actionSearch.update()
actionSearch.owner = nil
precondition(actionSearch.handle("enter") && p.hidden)
p.hidden = false
p.rebuild()
let testDiff = makeWindow("Test diff", 640, 400)
let testID = "diff." + p.prefs
app.layouts.restore(testDiff, id: testID, fallback: p.win.frame)
precondition(testDiff.frame == p.win.frame)
testDiff.setContentSize(NSSize(width: 710, height: 475))
let custom = testDiff.frame
app.layouts.save(testDiff, id: testID)
testDiff.setFrame(p.win.frame, display: false)
app.layouts.restore(testDiff, id: testID, fallback: p.win.frame)
precondition(testDiff.frame.size == custom.size)

print("Divider, Git keyboard, action search, editor focus and diff frame checks passed")

let comparison = Difference(p.root, ["example.rs"], 0, "HEAD", "local", frame: p.win.frame)
let leftCode = comparison.lhs.1
let rightCode = comparison.rhs.1
let kinds: [UInt8] = [0, 1, 1, 0, 2, 3, 0]
let sample: Rows = [
  [0, 1, 1424, 1424], [1, 2, 0, 1425], [0, 1, 1425, 1427], [2, 1, 1426, 0], [3, 1, 1427, 1428],
  [0, 1, 1428, 1429],
]
comparison.strip.kinds = kinds
comparison.connectors.configure(kinds)
comparison.changes = [1, 4, 5]
comparison.view.layoutSubtreeIfNeeded()
leftCode.loadComparison(["start\ncommon\ndeleted\nold\nend\n", [[3, 0, 3]]], sample, kinds)
rightCode.loadComparison(
  ["start\ninserted\nsecond\ncommon\nnew\nend\n", [[4, 0, 3]]], sample, kinds)
precondition(!leftCode.isEditable && !rightCode.isEditable)
precondition(leftCode.string == "start\ncommon\ndeleted\nold\nend\n")
precondition(rightCode.numbers.indices.map { rightCode.numbers[$0] } == [1424, 1425, 1426, 1427, 1428, 1429])
precondition(leftCode.highlights.first?.location == leftCode.starts[3])
precondition(rightCode.highlights.first?.location == rightCode.starts[4])
precondition(comparison.connectors.runs.count == 3)
comparison.go(1)
precondition(comparison.active === rightCode && comparison.position.stringValue == "Ln 1425  Col 1")
let startCaret = rightCode.caretRect!
precondition(comparison.handle("down") && comparison.position.stringValue == "Ln 1426  Col 1")
precondition(rightCode.caretRect!.minY - startCaret.minY == rightCode.diffHeight)
precondition(comparison.handle("right") && comparison.position.stringValue == "Ln 1426  Col 2")
precondition(comparison.handle("up") && comparison.position.stringValue == "Ln 1425  Col 2")
precondition(comparison.handle("f7") && comparison.active === leftCode && leftCode.caretLine == 2)
precondition(comparison.handle("$f7") && comparison.active === rightCode)
precondition(
  comparison.handle("^$tab") && comparison.active === leftCode && leftCode.caretLine == 1)
comparison.win.close()
for kinds in [[], [0,0,3,0], [0,1,1,3,2,2,0], [2,2,2], [1,1,1]] as [[UInt8]] {
  for left in [true,false] {
    let map = DiffLines(kinds, left: left)
    let kept = kinds.indices.filter { kinds[$0] != (left ? 1 : 2) }
    precondition(map.count == kept.count && map.row(map.count) == kinds.count)
    for (line,row) in kept.enumerated() { precondition(map.row(line) == row) }
    for row in 0...kinds.count { precondition(map.line(row) == kept.filter { $0 < row }.count) }
  }
}
var foldedNumbers = DiffNumbers()
for n in [1, 2, 0, 78, 79, 0, 120] {
  foldedNumbers.append(start: n, count: 1, capacity: 7)
}
precondition(foldedNumbers.indices.map { foldedNumbers[$0] } == [1, 2, 0, 78, 79, 0, 120])
print("Diff mapping, word marks, caret, line numbers, arrows and change navigation passed")

// Recreate a project from its saved state, including a non-last active tab.
p.openFile(p.root + "/README.md")
p.code.setSelectedRange(NSRange(location: 3, length: 0))
p.showTree = false
p.showGit = true
p.persist()
let restored = Project(p.root)
defer { restored.timer?.invalidate() }
precondition(restored.opened == p.opened && restored.path == p.path)
precondition(restored.code.selectedRange().location == 3)
precondition(restored.showGit && !restored.showTree)
app.quitting = false
app.projects = [p, restored]
precondition(!app.shouldQuitOnCommandQ(p.win) && !app.shouldQuitOnCommandQ(restored.win))
app.projects = [p]
app.recordWindows()
precondition(defaults.stringArray(forKey: "windows") == [p.root])
p.windowWillClose(Notification(name: NSWindow.willCloseNotification))
precondition(defaults.stringArray(forKey: "windows") == [])
defaults.removeObject(forKey: p.prefs)
defaults.removeObject(forKey: "windows")
print("Session restoration and closing last window passed")

do {
  let status = Project(root.path, standalone: true)
  defer { status.timer?.invalidate() }
  status.win.setContentSize(NSSize(width: 800, height: 550))
  status.openFile(root.appendingPathComponent("src/nested/a.rs").path)
  status.code.setSelectedRange(NSRange(location: 3, length: 0))
  status.info()
  status.setBranch("feature/" + String(repeating: "long-name", count: 10))
  precondition(status.show.parts == [root.lastPathComponent, "src", "nested", "a.rs"])
  precondition(status.position.stringValue == "1:4" && status.encoding.stringValue == "UTF-8")
  precondition(status.show.frame.maxX <= status.position.frame.minX)
  precondition(status.position.frame.maxX < status.encoding.frame.minX)
  precondition(status.encoding.frame.maxX < status.git.frame.minX)
  precondition(status.git.frame.maxX < status.statusBar.bounds.width)
  status.show.performClick(nil)
  precondition(status.showTree)
  status.git.performClick(nil)
  precondition(!status.showGit)
  status.toggleGit()
  precondition(status.showGit && status.log.frame.minY == status.statusBar.frame.maxY)
  status.large = true
  status.lines = 159803112
  status.code.offset = 59123084
  status.layout()
  status.info()
  precondition(status.position.stringValue == "59123085:4")
  precondition(!status.show.isHidden && !status.tail.isHidden && !status.slider.isHidden)
  precondition(status.show.frame.maxX <= status.pageSummary.frame.minX)
  precondition(status.pageSummary.frame.maxX < status.slider.frame.minX)
  precondition(status.tail.frame.maxX < status.position.frame.minX)
  status.statusMessage("Searching…")
  precondition(status.show.isHidden && !status.footer.isHidden)
  status.info()
  precondition(!status.show.isHidden && status.footer.isHidden)
  print("Breadcrumbs, status controls and narrow large-file layout passed")
}

do {
  let folder = root.appendingPathComponent("blame")
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  func git(_ args: [String]) throws {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    task.currentDirectoryURL = folder
    task.arguments = ["-c", "user.name=PE Test", "-c", "user.email=test@example.invalid",
                      "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args
    try task.run()
    task.waitUntilExit()
    precondition(task.terminationStatus == 0)
  }
  let file = folder.appendingPathComponent("sample file.rs")
  let original = "one\ntwo\nthree\n"
  try original.write(to: file, atomically: true, encoding: .utf8)
  try git(["init", "-q"])
  try git(["add", "--", file.lastPathComponent])
  try git(["commit", "-qm", "fixture"])
  let project = Project(folder.path, standalone: true)
  defer { project.timer?.invalidate() }
  project.openFile(file.path)
  let editor = project.code
  let width = editor.gutter
  func gutterMenu() -> NSMenu {
    let point = editor.convert(NSPoint(x: editor.visibleRect.minX + 15, y: 14), to: nil)
    let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
      timestamp: 0, windowNumber: project.win.windowNumber, context: nil, eventNumber: 1,
      clickCount: 1, pressure: 1)!
    return editor.menu(for: event)!
  }
  func waitForBlame() {
    let deadline = Date().addingTimeInterval(5)
    while editor.blame?.runs.isEmpty == true && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(editor.blame?.run(at: 0)?.author == "PE Test", editor.blame?.status ?? "off")
  }
  let menu = gutterMenu()
  precondition(menu.items.count == 1 && menu.items[0].title == "Annotate with Git Blame")
  menu.performActionForItem(at: 0)
  waitForBlame()
  precondition(editor.gutter > width && gutterMenu().items[0].state == .on)
  let run = editor.blame!.run(at: 1)!
  precondition(run.hash.count == 40 && run.date.count == 17)
  precondition(run.date.prefix(10) == Substring(displayDateFormatter().string(from: Date())))
  let example = Calendar(identifier: .gregorian).date(from: DateComponents(
    year: 2024, month: 1, day: 5, hour: 14, minute: 7))!
  precondition(displayDateFormatter().string(from: example) == "05.01.2024")
  precondition(displayDateFormatter(withTime: true).string(from: example) == "05.01.2024, 14:07")
  precondition(run.summary == "fixture" && run.email == "<test@example.invalid>")
  project.filter.stringValue = "unrelated-query"
  project.view.layoutSubtreeIfNeeded()
  let location = editor.convert(NSPoint(x: 40, y: editor.textContainerOrigin.y + 6), to: nil)
  let hover = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
    timestamp: 0, windowNumber: project.win.windowNumber, context: nil, eventNumber: 0,
    clickCount: 0, pressure: 0)!
  editor.blame!.mouseMoved(with: hover)
  RunLoop.current.run(until: Date().addingTimeInterval(0.55))
  precondition(project.view.subviews.last?.subviews.contains(where: { ($0 as? Button)?.title == run.hash }) == true, "Missing hover link")
  let link = project.view.subviews.last!.subviews.compactMap { $0 as? Button }.first!
  let linkCenter = link.convert(NSPoint(x: 45, y: 10), to: project.view)
  precondition(project.view.hitTest(linkCenter) === link)
  let originalCursor = NSCursor.current
  func hoverOverCard(_ point: NSPoint) {
    let event = NSEvent.mouseEvent(with: .mouseMoved, location: project.view.convert(point, to: nil),
      modifierFlags: [], timestamp: 0, windowNumber: project.win.windowNumber, context: nil,
      eventNumber: 0, clickCount: 0, pressure: 0)!
    editor.blame!.mouseMoved(with: event)
  }
  hoverOverCard(linkCenter)
  precondition(NSCursor.current == NSCursor.pointingHand)
  let besideHash = link.convert(NSPoint(x: link.bounds.maxX + 5, y: 10), to: project.view)
  precondition(project.view.hitTest(besideHash) !== link)
  hoverOverCard(besideHash)
  precondition(NSCursor.current == NSCursor.arrow)
  originalCursor.set()
  link.performClick(nil)
  let deadline = Date().addingTimeInterval(5)
  while project.files.items.isEmpty && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
  }
  precondition(project.showGit && project.mode == "Log" && project.commit == run.hash)
  precondition(project.log.item.str(0) == run.hash && project.files.item.str(0) == file.lastPathComponent)
  precondition(project.win.firstResponder === project.log.table)
  project.win.makeFirstResponder(editor)
  editor.insertText("edit", replacementRange: NSRange(location: 4, length: 3))
  waitForBlame()
  precondition(editor.blame!.run(at: 1)?.author == "Local changes")
  precondition(editor.blame!.run(at: 2)?.hash == run.hash)
  let disk = try String(contentsOf: file, encoding: .utf8)
  precondition(disk == original)
  project.openFile(root.appendingPathComponent("README.md").path)
  precondition(editor.blame == nil && editor.gutter == width)
  project.openFile(file.path)
  precondition(editor.blame != nil)
  gutterMenu().performActionForItem(at: 0)
  RunLoop.current.run(until: Date().addingTimeInterval(0.1))
  precondition(editor.blame == nil && editor.gutter == width)
  print("Gutter menu, Git blame, unsaved edits, tab switching and cancellation passed")
}

// Simulate hot-plugging displays without changing the user's actual desktop.
do {
  let suite = "PE.layout-tests." + UUID().uuidString
  let storage = UserDefaults(suiteName: suite)!
  defer { storage.removePersistentDomain(forName: suite) }
  func display(_ name: String, _ x: CGFloat = 0, _ width: CGFloat = 1920, _ height: CGFloat = 1080)
    -> DisplaySetup.Screen
  {
    let rect = NSRect(x: x, y: 0, width: width, height: height)
    return .init(id: name, frame: rect, visible: rect)
  }
  let home = DisplaySetup(screens: [display("home")])
  let office = DisplaySetup(screens: [display("work")])
  let laptop = DisplaySetup(screens: [display("internal", 0, 1280, 800)])
  let dual = DisplaySetup(screens: [display("home", -1920), display("internal", 0, 1280, 800)])
  precondition(dual.key == DisplaySetup(screens: dual.screens.reversed()).key)
  precondition(home.key != office.key && home.key != dual.key)
  let right = NSRect(x: 50, y: 20, width: 900, height: 650)
  let left = NSRect(x: -1800, y: 10, width: 1020, height: 700)
  let reordered = DisplaySetup(screens: [display("internal", -1280, 1280, 800), display("home")])
  precondition(reordered.restored(dual.placement(left), fallback: .zero)
    == left.offsetBy(dx: 1920, dy: 0))
  precondition(reordered.restored(dual.placement(right), fallback: .zero)
    == right.offsetBy(dx: -1280, dy: 0))
  precondition(laptop.screens[0].visible.contains(laptop.restored(nil, fallback: left)))
  var active = home
  let layouts = WindowLayouts(defaults: storage, displays: { active })
  let first = Project(root.path, standalone: true)
  let second = Project(root.appendingPathComponent("src").path, standalone: true)
  let windows = [first, second]
  defer { for project in windows { project.timer?.invalidate() } }
  first.openFile(root.appendingPathComponent("README.md").path)
  second.openFile(root.appendingPathComponent("src/main.swift").path)
  let paths = windows.map(\.path)
  let frames = [
    [NSRect(x: 10, y: 20, width: 900, height: 650), NSRect(x: 930, y: 50, width: 920, height: 690)],
    [NSRect(x: 400, y: 0, width: 970, height: 610), NSRect(x: 40, y: 125, width: 880, height: 740)],
    [NSRect(x: 0, y: 0, width: 1180, height: 780), NSRect(x: 300, y: 5, width: 950, height: 615)],
  ]
  let search = ActionPalette()
  search.prepare(first,first.win)
  let searchFrames = [NSRect(x:150,y:120,width:920,height:670),
    NSRect(x:300,y:80,width:770,height:540), NSRect(x:100,y:80,width:740,height:490)]
  let setups = [home, office, laptop]
  for i in setups.indices {
    active = setups[i]
    if i > 0 {
      // A system move on disconnect must not replace the previous profile.
      first.win.setFrame(right, display: false)
      layouts.save(first.win, id: first.prefs)
      layouts.switchSetup(windows)
    }
    search.win.setFrame(searchFrames[i],display:false)
    layouts.save(search.win,id:search.layoutID)
    for (n, project) in windows.enumerated() {
      project.side = CGFloat(200 + 30 * i + n)
      project.bottom = CGFloat(180 + 40 * i + n)
      project.win.setFrame(frames[i][n], display: false)
      layouts.save(project.win, id: project.prefs, panels: project.panelSizes)
    }
  }
  for i in [1, 0, 2, 0] {
    active = setups[i]
    layouts.switchSetup(windows, search: search)
    precondition(search.win.frame == searchFrames[i])
    for (n, project) in windows.enumerated() {
      precondition(project.win.frame == frames[i][n], "unexpected frame \(project.win.frame)")
      precondition(project.side == CGFloat(200 + 30 * i + n))
      precondition(project.bottom == CGFloat(180 + 40 * i + n))
      precondition(project.path == paths[n])
    }
  }
  let restarted = WindowLayouts(defaults: storage, displays: { active })
  first.win.setFrame(right, display: false)
  first.restoreLayout(restarted)
  let newSearch = ActionPalette()
  newSearch.prepare(second,second.win)
  newSearch.restoreLayout(restarted)
  precondition(newSearch.win.frame == searchFrames[0])
  precondition(first.win.frame == frames[0][0])
  let session = Application()
  session.projects = windows
  session.layouts = restarted
  let notification = Notification(name: NSApplication.didChangeScreenParametersNotification)
  active = laptop
  session.applicationDidChangeScreenParameters(notification)
  active = office
  session.applicationDidChangeScreenParameters(notification)
  RunLoop.current.run(until: Date().addingTimeInterval(0.8))
  precondition(first.win.frame == frames[1][0] && second.win.frame == frames[1][1])
  precondition(session.projects[0] === first && session.projects[1] === second)
  precondition(session.projects.map(\.path) == paths)
  print("Independent home, office, laptop and reordered dual-display layouts passed")
}

do {
  let menu = BranchMenu()
  menu.loadView()
  menu.current = "main"
  menu.branches = [["refs/heads/main","main"], ["refs/heads/topic/fix","topic/fix"],
    ["refs/remotes/origin/main","origin/main"]]
  menu.update()
  precondition(menu.list.item.str(0) == "refs/heads/main")
  precondition(menu.list.items.contains { $0.str(1) == "topic" })
  menu.query.stringValue = "fix"
  menu.update()
  precondition(menu.list.item.str(0) == "refs/heads/topic/fix")
  let popupHost = makeWindow("Branch menu test", 1000, 800)
  popupHost.contentView!.addSubview(menu.view)
  let oldProjects = app.projects
  app.projects = [p]
  defer { app.projects = oldProjects }
  p.branchMenu = menu
  let editorSize = p.code.textSize
  let resultSize = PaneZoom(.results).size
  precondition(popupHost.makeFirstResponder(menu.query))
  let field = menu.query.currentEditor()!
  field.selectedRange = NSRange(location: 1, length: 2)
  for (key, size) in [("@0", 14), ("@+", 15), ("@-", 14), ("@-", 13), ("@0", 14)] {
    app.zoom(zoomCommand(key, 0)!, in: popupHost)
    precondition(menu.query.font?.pointSize == CGFloat(size) && field.font?.pointSize == CGFloat(size))
    precondition(menu.query.currentEditor() === field && field.selectedRange == NSRange(location: 1, length: 2))
    precondition(menu.query.stringValue == "fix" && menu.list.item.str(0) == "refs/heads/topic/fix")
    let cell = menu.list.render!(menu.list.index, menu.list.item)
    let title = cell.subviews.compactMap { $0 as? NSTextField }.first!
    precondition(title.font?.pointSize == CGFloat(size))
    precondition(menu.list.table.rowHeight == menu.list.zoom.rowHeight)
    precondition(menu.list.frame.maxY < menu.query.frame.minY)
    precondition(BranchMenu().list.zoom.size == CGFloat(size - 1))
    precondition(p.code.textSize == editorSize && PaneZoom(.results).size == resultSize)
  }
  popupHost.makeFirstResponder(nil)
  menu.view.removeFromSuperview()
  p.branchMenu = nil
  menu.query.stringValue = "push"
  menu.update()
  precondition(menu.list.item.str(0) == "push")
  menu.query.stringValue = "origin"
  menu.update()
  precondition(menu.list.item.str(0) == "refs/remotes/origin/main")
  let outline = CommitFiles()
  outline.load([["cli/src/main.rs","M"],["cli/tests/cli.rs","A"],["cli/tests/t.rs","D"],["README.md","M"]])
  precondition(outline.items.count == 8 && outline.paths.count == 4)
  precondition(outline.selectedNode?.name == "main.rs")
  let paths = outline.paths
  outline.navigate("left")
  precondition(outline.selectedNode?.path == "cli/src")
  outline.navigate("left")
  precondition(outline.items.count == 7 && outline.paths == paths)
  outline.navigate("right")
  precondition(outline.items.count == 8)
  outline.pick(0)
  precondition(outline.selectedNode?.total == 4)
  outline.toggleFolder()
  precondition(outline.items.count == 1 && outline.paths == paths)
  outline.load([["src","D"],["src/hello","A"]])
  precondition(outline.paths.count == 2)
  print("Branch and action search, grouped commit files, counts and folding passed")
}
