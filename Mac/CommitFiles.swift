import Cocoa

private final class CommitFileCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("CommitFileCell")
  let arrow = NSImageView()
  let icon = NSImageView()
  let name = label("", ink)
  private var depth = 0
  private var fontSize: CGFloat = 13

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.reuseID
    arrow.contentTintColor = ink
    icon.contentTintColor = ink
    add(arrow, icon, name)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(_ row: Row, collapsed: Set<String>, zoom: PaneZoom) {
    let n = row[2] as! ChangeNode
    depth = row.num(3)
    fontSize = zoom.size
    let font = uiFont(fontSize)
    name.font = font
    if n.folder {
      let title = NSMutableAttributedString(
        string: n.name, attributes: [.foregroundColor: ink, .font: font])
      let suffix =
        (n.name.isEmpty ? "" : "  ") + String(n.total) + (n.total == 1 ? " file" : " files")
      title.append(
        NSAttributedString(
          string: suffix,
          attributes: [.foregroundColor: muted, .font: uiFont(fontSize - 1)]))
      name.attributedStringValue = title
      arrow.image = symbolImage(
        collapsed.contains(n.path) ? "chevron.right" : "chevron.down",
        pointSize: fontSize * 0.72, weight: .medium)
      arrow.isHidden = false
      icon.image = symbolImage("folder", pointSize: fontSize, weight: .regular)
    } else {
      name.textColor = n.status == "D" ? red : n.status == "A" ? green : accent
      name.stringValue = n.name
      arrow.image = nil
      arrow.isHidden = true
      let ext = n.name.ns.pathExtension.lowercased()
      let symbol = ExplorerIcon.style(n.name, folder: false, expanded: false).symbol
      let plain = ["rs", "py", "txt", "log"].contains(ext) || symbol == "doc"
      icon.image = symbolImage(plain ? "text.alignleft" : symbol, pointSize: fontSize, weight: .regular)
    }
    toolTip = n.folder ? n.path : n.status + "  " + n.path
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    let start = 4 + min(w * 0.4, CGFloat(depth) * fontSize * 1.55)
    let x = start + fontSize * 3.35
    arrow.place(start, 0, fontSize, h)
    icon.place(start + fontSize * 1.35, 0, fontSize * 1.55, h)
    let height = ceil(name.intrinsicContentSize.height)
    name.place(x, floor((h - height) / 2), w - x - 8, height)
  }
}

// The visible outline includes directories. Diff navigation always uses the
// complete file order, including files inside collapsed directories.
final class CommitFiles: List {
  private var root: ChangeNode?
  private var collapsed = Set<String>()
  private(set) var paths = [String]()
  var selectedNode: ChangeNode? { item.count > 2 ? item[2] as? ChangeNode : nil }

  init() {
    super.init(.changedFiles, EditorTab.strip)
    table.target = self
    table.action = #selector(clicked)
    render = { [weak self] _, row in self?.cell(row) ?? NSView() }
    reuse = { [weak self] table, _, row in
      guard let s = self else { return NSView() }
      let v =
        (table.makeView(withIdentifier: CommitFileCell.reuseID, owner: nil) as? CommitFileCell)
        ?? CommitFileCell(frame: .zero)
      v.configure(row, collapsed: s.collapsed, zoom: s.zoom)
      return v
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  func load(_ changes: Rows, selecting old: String = "") {
    collapsed.removeAll()
    paths = []
    guard !changes.isEmpty else {
      root = nil
      items = []
      return
    }
    let tree = ChangeNode("", "", "", "files")
    for row in changes { tree.add(row.str(0), status: row.str(1)) }
    root = tree
    reload(selecting: old, directory: false)
    if old.isEmpty { contentView.scroll(to: .zero) }
  }

  private func reload(selecting path: String, directory: Bool) {
    guard let root else { return }
    var rows = Rows()
    let collectPaths = paths.isEmpty
    func visit(_ node: ChangeNode, _ depth: Int, _ visible: Bool) {
      if visible { rows.append([node.path, node.status, node, depth]) }
      if !node.folder {
        if collectPaths { paths.append(node.path) }
        return
      }
      let expanded = visible && !collapsed.contains(node.path)
      if expanded || collectPaths {
        for child in node.orderedChildren { visit(child, depth + 1, expanded) }
      }
    }
    visit(root, 0, true)
    items = rows
    pick(
      rows.firstIndex { $0.str(0) == path && $0.str(1).isEmpty == directory }
        ?? rows.firstIndex { !$0.str(1).isEmpty } ?? 0)
  }

  private func cell(_ row: Row) -> NSView {
    let v = CommitFileCell(frame: .zero)
    v.configure(row, collapsed: collapsed, zoom: zoom)
    return v
  }

  @objc private func clicked() {
    if table.clickedRow >= 0 { toggleFolder() }
  }
  @discardableResult func toggleFolder() -> Bool {
    guard let n = selectedNode, n.folder else { return false }
    if !collapsed.insert(n.path).inserted { collapsed.remove(n.path) }
    reload(selecting: n.path, directory: true)
    return true
  }
  func navigate(_ key: String) {
    guard let n = selectedNode else { return }
    let depth = item.num(3)
    if key == "right" {
      if collapsed.contains(n.path) && n.folder {
        toggleFolder()
      } else if n.folder {
        pick(index + 1)
      }
    } else if n.folder && !collapsed.contains(n.path) {
      toggleFolder()
    } else if let parent = items[..<index].lastIndex(where: { $0.num(3) < depth }) {
      pick(parent)
    }
  }
}
