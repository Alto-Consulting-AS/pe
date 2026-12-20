import Cocoa

// Run with the same optimized compiler settings as PE, without ordering a window front.
let application = NSApplication.shared
application.setActivationPolicy(.prohibited)
let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: dir) }
let path = dir.appendingPathComponent("sample.rs").path
let small = dir.appendingPathComponent("small.rs").path
try autoreleasepool {
  let text = (0..<30000).map { "    let value_\($0) = config.get(\"mode\").unwrap_or_default();\n" }
    .joined()
  try text.write(toFile: path, atomically: true, encoding: .utf8)
  try String(text.prefix(4000)).write(toFile: small, atomically: true, encoding: .utf8)
}
func memory(_ label: String) {
  var info = rusage_info_v2()
  withUnsafeMutablePointer(to: &info) { ptr in
    ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      precondition(proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) == 0)
    }
  }
  print(label, String(format: "%.1f MiB", Double(info.ri_phys_footprint) / 1_048_576))
}
func bench(_ label: String, _ count: Int, _ body: (Int) -> Void) {
  var times = [Double]()
  for i in 0..<count {
    let start = DispatchTime.now().uptimeNanoseconds
    autoreleasepool { body(i) }
    times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
  }
  times.sort()
  print(label, String(format: "median %.2f ms, max %.2f ms", times[count / 2], times.last!))
  memory(label)
}
let changed = ProcessInfo.processInfo.environment["PE_CHANGED_DIFF"] == "1"
if changed {
  // Use a local Git tree as the reference without creating any commits.
  func git(_ arguments: [String]) throws -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    task.currentDirectoryURL = dir
    task.arguments = arguments
    let output = Pipe()
    task.standardOutput = output
    try task.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    precondition(task.terminationStatus == 0)
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
  }
  _ = try git(["init", "-q"])
  _ = try git(["add", "sample.rs"])
  _ = try git(["update-ref", "refs/tags/baseline", git(["write-tree"])])
  try autoreleasepool {
    let original = try String(contentsOfFile: path, encoding: .utf8)
    let edited = original.replacingOccurrences(of: "value_14000 ", with: "changed_value ")
    try edited.write(toFile: path, atomically: true, encoding: .utf8)
  }
}
let p = Project(dir.path)
p.timer?.invalidate()
p.view.layoutSubtreeIfNeeded()
memory("empty")
p.openFile(small)
bench("open", 1) { _ in p.openFile(path) }
bench("switch pair", 5) { _ in
  p.openFile(small)
  p.openFile(path)
}
let code = p.code
bench("scroll", 35) { i in
  p.scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(i) * 1800))
  code.colorize()
}
code.jump(30)
bench("edit", 20) { _ in code.insertText("x", replacementRange: code.selectedRange()) }
precondition(code.starts.count == 30001)
autoreleasepool {
  let f = Finder(p, "Go to File")
  f.view.layoutSubtreeIfNeeded()
  f.results.items = (1...10).map { [path, $0 * 2300, "test", 0, 0, 0] as Row }
  bench("preview", 10) { i in f.results.pick(i) }
}
memory("after preview")
weak var closedPane: Code?
let comparisons = Int(ProcessInfo.processInfo.environment["PE_DIFF_COUNT"] ?? "1") ?? 1
bench("diff", max(1, comparisons)) { _ in
  let d = Difference(dir.path, ["sample.rs"], 0, "local", "local", frame: p.win.frame)
  d.view.layoutSubtreeIfNeeded()
  let r = call(
    "diff",
    ["p": dir.path, "file": "sample.rs", "left": changed ? "baseline" : "local", "rev": "local"])
  precondition(r.error.isEmpty, r.error)
  if changed { precondition(!r.row.rows(0).filter { $0.num(0) == 3 }.isEmpty) }
  let rows = r.row.rows(0)
  let kinds = rows.flatMap { repeatElement(UInt8($0.num(0)), count: $0.num(1)) }
  for v in [d.lhs.1, d.rhs.1] {
    v.loadComparison(r.row[v.isLeft ? 2 : 3] as! Row, rows, kinds)
    precondition(v.numbers.count == 30000)
  }
  memory("diff loaded")
  closedPane = d.lhs.1
  d.win.close()
}
memory("after close")
precondition(closedPane?.body.length ?? 0 == 0, "Closed diff retained document text")

// Keep search churn separate from the editor and diff measurements.
RunLoop.current.run(until: Date().addingTimeInterval(0.15))
memory("settled")
let bracketTest = Code.make(false).1
bracketTest.load(String(repeating: "(", count: 32) + String(repeating: "a", count: 12000))
bench("unmatched", 5) { _ in precondition(bracketTest.enclosing(32, 32) == nil) }
bracketTest.load(String(repeating: "text ", count: 21000))
bench("plain caret", 10) { _ in precondition(bracketTest.enclosing(101000, 101000) == nil) }
app.menus()
let paletteWindow = app.palette
paletteWindow.prepare(p, p.win)
bench("filter action", 40) { i in
  paletteWindow.query.stringValue = ["o", "op", "open", ""][i % 4]
  paletteWindow.update()
}
bench("search tab cycle", 30) { _ in
  for tab in ActionPalette.Tab.allCases {
    paletteWindow.selectTab(tab)
    paletteWindow.win.contentView?.layoutSubtreeIfNeeded()
  }
}
RunLoop.current.run(until: Date().addingTimeInterval(0.35))
memory("after search")
paletteWindow.owner = nil
paletteWindow.dismiss()
RunLoop.current.run(until: Date().addingTimeInterval(0.15))
memory("search closed")
bench("jump end", 1) { _ in
  code.jump(29999)
  precondition(code.selectedRange().location == code.starts[29999])
}
bench("jump across", 8) { i in
  code.jump([0, 23000, 5000, 29500, 14000, 300, 20000, 10000][i])
}

// Report both the last interaction and the natural idle footprint. Keep the
// document open and let normal AppKit and allocator cleanup run without forcing it.
RunLoop.current.run(until: Date().addingTimeInterval(3))
memory("idle with document")
