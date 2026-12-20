import Cocoa

private final class LocationRowCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("LocationRowCell")
  let icon = NSImageView()
  let name = label("", ink)
  let detail = label("")

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.reuseID
    name.font = uiFont(14, .medium)
    add(icon, name, detail)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(_ row: Row) {
    let path = row.str(0)
    let isFolder = row[1] as? Bool == true
    icon.image = symbolImage(isFolder ? "folder.fill" : "doc.text", pointSize: 16, weight: .regular)
    icon.contentTintColor = isFolder ? accent : green
    let ns = path as NSString
    name.stringValue = ns.lastPathComponent
    detail.stringValue = ns.abbreviatingWithTildeInPath
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let width = (bounds.width > 0 ? bounds.width : 600) - 74
    icon.place(18, 14, 23, 23)
    name.place(54, 24, width, 20)
    detail.place(54, 5, width, 17)
  }
}

final class Locations: NSObject, NSWindowDelegate, NSSearchFieldDelegate {
  let win = makeWindow("Recent Locations", 680, 464)
  let search = NSSearchField()
  let list = List(.results, base)
  let message = label()
  private var paths = [String]()

  override init() {
    super.init()
    let view = Surface()
    win.delegate = self
    win.contentView = view
    win.isRestorable = false
    let title = label("Recent Locations", ink)
    title.font = .systemFont(ofSize: 19, weight: .semibold)
    search.placeholderString = "Search by name or path"
    search.delegate = self
    let folder = Button("Open Folder…") { app.openProject() }
    let file = Button("Open File…") { app.openDocument() }
    let open = Button("Open") { [weak self] in self?.openSelection() }
    open.bg(C(0x285ca5))
    view.add(title, search, list, message, folder, file, open)
    view.resize = { [weak self, weak view] in
      guard let s = self, let view else { return }
      let w = view.bounds.width
      let h = view.bounds.height
      title.place(20, h - 43, w - 40, 28)
      s.search.place(18, h - 82, w - 36, 30)
      s.list.place(0, 56, w, h - 150)
      s.message.place(18, 18, w - 372, 20)
      file.place(w - 348, 13, 105, 30)
      folder.place(w - 237, 13, 124, 30)
      open.place(w - 106, 13, 88, 30)
    }
    list.table.rowHeight = 50
    list.render = { _, row in
      let v = LocationRowCell(frame: .zero)
      v.configure(row)
      return v
    }
    list.reuse = { table, _, row in
      let v =
        (table.makeView(withIdentifier: LocationRowCell.reuseID, owner: nil) as? LocationRowCell)
        ?? LocationRowCell(frame: .zero)
      v.configure(row)
      return v
    }
    list.open = { [weak self] _ in self?.openSelection() }
  }
  func show() {
    paths = app.locations
    search.stringValue = ""
    filter()
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(search)
  }
  func controlTextDidChange(_ obj: Notification) { filter() }
  func filter() {
    let terms = search.stringValue.split(whereSeparator: { $0.isWhitespace })
    list.items = paths.filter { path in
      terms.allSatisfy { path.localizedCaseInsensitiveContains(String($0)) }
    }.map { [$0, app.recent.contains($0)] }
    list.pick(0)
    message.stringValue =
      paths.isEmpty
      ? "Open a folder or file to get started."
      : list.items.isEmpty ? "No matching locations" : "↑ ↓  Select     Return  Open"
  }
  func openSelection() {
    guard !list.item.isEmpty else { return }
    if !app.open(list.item.str(0)) { message.stringValue = "Location unavailable" }
  }
  func handle(_ key: String) -> Bool {
    switch key {
    case "enter": openSelection()
    case "up", "down": list.pick(list.index + (key == "up" ? -1 : 1))
    case "esc", "@w": win.close()
    default: return false
    }
    return true
  }
}
