import Cocoa
import Darwin.malloc

private var reclaimWork: DispatchWorkItem?
func reclaimMemory() {
  reclaimWork?.cancel()
  reclaimWork = nil
  malloc_zone_pressure_relief(nil, 0)
}
func scheduleReclaim(_ delay: TimeInterval = 2.0) {
  reclaimWork?.cancel()
  let item = DispatchWorkItem {
    reclaimWork = nil
    malloc_zone_pressure_relief(nil, 0)
  }
  reclaimWork = item
  DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
}

func displayDateFormatter(withTime: Bool = false) -> DateFormatter {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.dateFormat = withTime ? "dd.MM.yyyy, HH:mm" : "dd.MM.yyyy"
  return formatter
}

typealias Dict = [String: Any]
typealias Row = [Any]
typealias Rows = [Row]
typealias C = NSColor
typealias R = NSRect
let base = C(0x202226)
let chrome = C(0x292c31)
let edge = C(0x393d44)
let ink = C(0xc4cedb)
let muted = C(0x929aa6)
let accent = C(0x77aaff)
let green = C(0x8acb93)
let red = C(0xf28b84)
let srgbWhite = C(0xffffff)
let srgbClear = C(srgbRed: 0, green: 0, blue: 0, alpha: 0)
extension C {
  convenience init(_ v: Int) {
    self.init(
      srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255,
      blue: CGFloat(v & 255) / 255, alpha: 1)
  }
}
// Existing windows keep their own sizes. New panes inherit the last size for their role.
struct PaneZoom {
  enum Role: String, CaseIterable {
    case explorer, localChanges, editor, gitLog, gitToolbar, branchMenu, findAction, changedFiles, commitMessage, results, preview, diff, tabs
  }
  let role: Role
  private(set) var size: CGFloat
  init(_ role: Role) {
    self.role = role
    let defaults = UserDefaults.standard
    let saved =
      defaults.object(forKey: "zoom." + role.rawValue) as? Int
      ?? defaults.integer(forKey: "fontSize")
    size = saved == 0 ? 13 : CGFloat(min(42, max(8, saved)))
  }
  mutating func adjust(_ delta: Int) {
    size = delta == 0 ? 13 : min(42, max(8, size + CGFloat(delta)))
    UserDefaults.standard.set(Int(size), forKey: "zoom." + role.rawValue)
  }
  var labelSize: CGFloat { role == .tabs ? size : max(8, size - 1) }
  var rowHeight: CGFloat {
    let height = ceil(size * 1.35)
    switch role {
    case .branchMenu: return height + 12
    case .findAction: return height + 11
    default: return height + 6
    }
  }
  var headerHeight: CGFloat { rowHeight + 11 }
}
private var monoFontCache = [CGFloat: NSFont]()
func mono(_ n: CGFloat) -> NSFont {
  if let cached = monoFontCache[n] { return cached }
  let font =
    NSFont(name: "JetBrainsMono-Regular", size: n)
    ?? .monospacedSystemFont(ofSize: n, weight: .regular)
  monoFontCache[n] = font
  return font
}
private struct FontKey: Hashable {
  let size: CGFloat
  let weight: CGFloat
  let mono: Bool
}
private var systemFontCache = [FontKey: NSFont]()
func uiFont(_ n: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
  let key = FontKey(size: n, weight: weight.rawValue, mono: false)
  if let cached = systemFontCache[key] { return cached }
  let font = NSFont.systemFont(ofSize: n, weight: weight)
  systemFontCache[key] = font
  return font
}
func monoSysFont(_ n: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
  let key = FontKey(size: n, weight: weight.rawValue, mono: true)
  if let cached = systemFontCache[key] { return cached }
  let font = NSFont.monospacedSystemFont(ofSize: n, weight: weight)
  systemFontCache[key] = font
  return font
}
private struct SymbolKey: Hashable {
  let name: String
  let pointSize: CGFloat
  let weight: CGFloat
  let tint: C?
}
private var symbolCache = [SymbolKey: NSImage]()
func symbolImage(
  _ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, tint: C? = nil
) -> NSImage? {
  let key = SymbolKey(name: name, pointSize: pointSize, weight: weight.rawValue, tint: tint)
  if let cached = symbolCache[key] { return cached }
  if symbolCache.count >= 128 { symbolCache.removeAll(keepingCapacity: true) }
  let result = drawAppIcon(name, pointSize: pointSize, weight: weight, tint: tint)
  symbolCache[key] = result
  return result
}
extension String {
  var url: URL { URL(fileURLWithPath: self) }
  // Foundation can return /var for a file enumerated under /private/var.
  var physicalPath: String {
    guard let resolved = realpath(self, nil) else { return self }
    defer { free(resolved) }
    return String(cString: resolved)
  }
  var name: String { url.lastPathComponent }
  var dir: String { url.deletingLastPathComponent().path }
  var ns: NSString { self as NSString }
  func rel(_ p: String) -> String { hasPrefix(p + "/") ? String(dropFirst(p.count + 1)) : self }
}
extension Array where Element == Any {
  func str(_ i: Int) -> String { indices.contains(i) ? self[i] as? String ?? "" : "" }
  func num(_ i: Int) -> Int { indices.contains(i) ? self[i] as? Int ?? 0 : 0 }
  func rows(_ i: Int) -> Rows { indices.contains(i) ? self[i] as? Rows ?? [] : [] }
}
@_silgen_name("editor_call_bytes") func bridgeBytes(
  _ ptr: UnsafePointer<UInt8>, _ len: Int,
  _ sides: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
  _ outLen: UnsafeMutablePointer<Int>?
) -> UnsafeMutablePointer<CChar>
@_silgen_name("editor_ticket") func setRustTicket(
  _ key: UnsafePointer<UInt8>, _ len: Int, _ gen: Int64)
@_silgen_name("editor_free") func releaseRust(_ ptr: UnsafeMutablePointer<CChar>)
struct Reply {
  var value: Any?
  var error: String = ""
  var row: Row { value as? Row ?? [] }
  var rows: Rows { value as? Rows ?? [] }
}
@discardableResult func call(_ op: String, _ args: Dict) -> Reply {
  if op == "ticket" {
    if var key = args["ticket"] as? String, !key.isEmpty {
      let gen = (args["gen"] as? Int).map(Int64.init) ?? -1
      key.withUTF8 { bytes in
        if let base = bytes.baseAddress { setRustTicket(base, bytes.count, gen) }
      }
    }
    return Reply(value: true)
  }
  do {
    var a = args
    a["op"] = op
    if op == "diff" { a["shareEqual"] = true }
    let data = try JSONSerialization.data(withJSONObject: a)
    let sideCount = op == "diff" ? 2 : (op == "preview" || op == "page") ? 1 : 0
    var sides = [UnsafeMutablePointer<CChar>?](repeating: nil, count: sideCount)
    var outLen = 0
    let ptr = data.withUnsafeBytes { raw -> UnsafeMutablePointer<CChar> in
      let bytes = raw.bindMemory(to: UInt8.self)
      return sides.withUnsafeMutableBufferPointer { buf in
        bridgeBytes(bytes.baseAddress!, bytes.count, buf.isEmpty ? nil : buf.baseAddress, &outLen)
      }
    }
    defer {
      releaseRust(ptr)
      for case let side? in sides { releaseRust(side) }
    }
    let r =
      try JSONSerialization.jsonObject(
        with: Data(bytesNoCopy: ptr, count: outLen, deallocator: .none)) as! Dict
    if sideCount == 2, var row = r["data"] as? Row {
      for i in sides.indices {
        if let text = sides[i], var side = row[i + 2] as? Row {
          side[0] = String(cString: text)
          row[i + 2] = side
        }
      }
      if sides[1] == nil, sides[0] != nil, row.count >= 4,
        (row[3] as? Row)?.first is NSNull {
        row[3] = row[2]
      }
      return Reply(value: row)
    }
    if sideCount == 1, let text = sides[0], var row = r["data"] as? Row {
      let slot = op == "preview" ? 1 : 2
      if row.indices.contains(slot) { row[slot] = String(cString: text) }
      return Reply(value: row)
    }
    return Reply(value: r["data"], error: r["error"] as? String ?? "")
  } catch { return Reply(error: error.localizedDescription) }
}
func work(_ op: String, _ a: Dict, _ then: @escaping (Reply) -> Void) {
  DispatchQueue.global(qos: .userInitiated).async {
    let r = call(op, a)
    DispatchQueue.main.async { then(r) }
  }
}
func copyText(_ s: String) {
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(s, forType: .string)
}
@discardableResult func alert(_ msg: String, _ buttons: [String] = ["OK"]) -> Int {
  let a = NSAlert()
  a.messageText = msg
  for b in buttons { a.addButton(withTitle: b) }
  return a.runModal().rawValue - 1000
}
func choose(_ folders: Bool = true) -> String? {
  let a = NSOpenPanel()
  a.canChooseDirectories = folders
  a.canChooseFiles = !folders
  return a.runModal() == .OK ? a.url?.path : nil
}
func ask(_ label: String, _ seed: String = "") -> String? {
  let a = NSAlert()
  a.messageText = label
  a.addButton(withTitle: "OK")
  a.addButton(withTitle: "Cancel")
  let t = NSTextField(string: seed)
  t.frame = R(x: 0, y: 0, width: 340, height: 25)
  a.accessoryView = t
  a.window.initialFirstResponder = t
  return a.runModal().rawValue == 1000 ? t.stringValue : nil
}
extension NSView {
  func bg(_ c: C) {
    wantsLayer = true
    layer?.backgroundColor = c.cgColor
  }
  func add(_ views: NSView...) { for v in views { addSubview(v) } }
  func place(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
    frame = R(x: x, y: y, width: max(0, w), height: max(0, h))
  }
}
class Surface: NSView {
  var resize: (() -> Void)?
  var fillColor: C? {
    didSet {
      guard fillColor != oldValue else { return }
      if fillColor != nil { wantsLayer = true }
      needsDisplay = true
    }
  }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {
    layer?.backgroundColor = fillColor?.cgColor
  }
  override func layout() {
    super.layout()
    resize?()
  }
}
final class Handle: NSView {
  private static let lineColor = muted.withAlphaComponent(0.45)
  var move: ((NSPoint) -> Void)?
  private var offset: CGFloat = 0
  override func mouseDown(with event: NSEvent) {
    offset = convert(event.locationInWindow, from: nil).x - bounds.midX
  }
  override func mouseDragged(with event: NSEvent) {
    var point = event.locationInWindow
    if bounds.height > bounds.width { point.x -= offset }
    move?(point)
  }
  override func draw(_ dirtyRect: NSRect) {
    guard bounds.height > bounds.width else { return }
    Self.lineColor.setFill()
    NSRect(x: floor(bounds.midX), y: 0, width: 1, height: bounds.height).fill()
  }
  override func resetCursorRects() {
    addCursorRect(bounds, cursor: bounds.width > bounds.height ? .resizeUpDown : .resizeLeftRight)
  }
}
class Button: NSButton {
  var run: () -> Void = {}
  convenience init(_ text: String, _ fn: @escaping () -> Void) {
    self.init(frame: .zero)
    run = fn
    title = text
    isBordered = false
    font = uiFont(12, .medium)
    contentTintColor = ink
    target = self
    action = #selector(go)
    focusRingType = .none
    bg(chrome)
    layer?.cornerRadius = 5
  }
  @objc func go() { run() }
}
func label(_ text: String = "", _ color: C = muted) -> NSTextField {
  let v = NSTextField(labelWithString: text)
  v.font = uiFont(12)
  v.textColor = color
  v.lineBreakMode = .byTruncatingMiddle
  return v
}
func makeWindow(_ title: String, _ w: CGFloat, _ h: CGFloat) -> NSWindow {
  let win = NSWindow(
    contentRect: R(x: 0, y: 0, width: w, height: h),
    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
  win.title = title
  win.colorSpace = .sRGB
  win.backgroundColor = chrome
  win.isReleasedWhenClosed = false
  win.center()
  win.minSize = NSSize(width: 620, height: 380)
  win.tabbingMode = .disallowed
  return win
}
class List: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
  let table = NSTableView()
  private(set) var zoom: PaneZoom
  var items = Rows() { didSet { table.reloadData() } }
  var render: ((Int, Row) -> NSView)?
  var reuse: ((NSTableView, Int, Row) -> NSView)?
  var select: ((Int) -> Void)?
  var open: ((Int) -> Void)?
  var context: ((Int) -> NSMenu?)?
  var index: Int { table.selectedRow }
  var item: Row { items.indices.contains(index) ? items[index] : [] }
  func pick(_ i: Int) {
    guard items.indices.contains(i) else { return }
    table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
    table.scrollRowToVisible(i)
  }
  init(_ role: PaneZoom.Role, _ color: C = chrome) {
    zoom = PaneZoom(role)
    super.init(frame: .zero)
    let col = NSTableColumn(identifier: .init("main"))
    col.resizingMask = .autoresizingMask
    table.addTableColumn(col)
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.headerView = nil
    table.rowHeight = zoom.rowHeight
    table.intercellSpacing = .zero
    table.backgroundColor = color
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.doubleAction = #selector(onOpen)
    table.focusRingType = .none
    documentView = table
    hasVerticalScroller = true
    autohidesScrollers = true
    backgroundColor = color
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc func onOpen() { if index >= 0 { open?(index) } }
  func numberOfRows(in tableView: NSTableView) -> Int { items.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    let cell =
      reuse?(tableView, row, items[row])
      ?? render?(row, items[row])
      ?? label("   " + items[row].str(0), ink)
    if let field = cell as? NSTextField { field.font = uiFont(zoom.labelSize) }
    return cell
  }
  func updateZoom(_ delta: Int) {
    zoom.adjust(delta)
    let selected = index
    let callback = select
    select = nil
    defer { select = callback }
    let first = table.row(at: contentView.bounds.origin)
    let visible = table.rows(in: contentView.bounds)
    table.rowHeight = zoom.rowHeight
    table.reloadData()
    if items.indices.contains(selected) {
      table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
    }
    if first >= 0 { contentView.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: first).minY)) }
    if selected >= 0 && NSLocationInRange(selected, visible) { table.scrollRowToVisible(selected) }
  }
  func tableViewSelectionDidChange(_ notification: Notification) {
    if index >= 0 { select?(index) }
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    let i = table.row(at: table.convert(event.locationInWindow, from: nil))
    return context?(i)
  }
}
final class Action: NSMenuItem {
  var fn: () -> Void = {}
  convenience init(_ name: String, _ f: @escaping () -> Void) {
    self.init(title: name, action: #selector(go), keyEquivalent: "")
    target = self
    fn = f
  }
  @objc func go() { fn() }
}
func makeActionMenu(_ buttons: [(String, () -> Void)]) -> NSMenu {
  let m = NSMenu()
  for (s, f) in buttons { m.addItem(Action(s, f)) }
  return m
}
func zoomCommand(_ key: String, _ code: UInt16) -> Int? {
  switch key {
  case "@+", "$@+", "@=", "$@=": return 1
  case "@-", "$@-", "@−", "@_": return -1
  case "@0": return 0
  default: break
  }
  guard key.hasPrefix("@") || key.hasPrefix("$@") else { return nil }
  switch code {
  case 24, 69: return 1
  case 27, 78: return -1
  default: return nil
  }
}
func key(_ event: NSEvent) -> String {
  let flags = event.modifierFlags
  let baseKey: String
  switch event.keyCode {
  case 53: baseKey = "esc"
  case 98: baseKey = "f7"
  case 126: baseKey = "up"
  case 125: baseKey = "down"
  case 123: baseKey = "left"
  case 124: baseKey = "right"
  case 36: baseKey = "enter"
  case 48: baseKey = "tab"
  case 116: baseKey = "pgup"
  case 121: baseKey = "pgdown"
  case 115: baseKey = "home"
  case 119: baseKey = "end"
  default: baseKey = event.charactersIgnoringModifiers?.lowercased() ?? ""
  }
  var prefix = ""
  if flags.contains(.control) { prefix += "^" }
  if flags.contains(.option) { prefix += "~" }
  if flags.contains(.shift) { prefix += "$" }
  if flags.contains(.command) { prefix += "@" }
  return prefix.isEmpty ? baseKey : prefix + baseKey
}
let fm = FileManager.default
func fileStat(_ path: String) -> (stamp: String, size: Int, isRegular: Bool)? {
  var st = stat()
  guard stat(path, &st) == 0 else { return nil }
  let isRegular = (st.st_mode & S_IFMT) == S_IFREG
  let s = "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)-\(st.st_size)-\(st.st_ino)"
  return (s, Int(st.st_size), isRegular)
}
func stamp(_ p: String) -> String { fileStat(p)?.stamp ?? "" }
func size(_ p: String) -> Int { fileStat(p)?.size ?? 0 }
