import Cocoa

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
    let n = row[2] as! ChangeNode
    let view = Surface()
    let arrow = NSImageView()
    let icon = NSImageView()
    let size = zoom.size
    let name = label(
      n.name, n.folder ? ink : n.status == "D" ? red : n.status == "A" ? green : accent)
    name.font = .systemFont(ofSize: size)
    if n.folder {
      let title = NSMutableAttributedString(
        string: n.name, attributes: [.foregroundColor: ink, .font: name.font!])
      let suffix =
        (n.name.isEmpty ? "" : "  ") + String(n.total) + (n.total == 1 ? " file" : " files")
      title.append(
        NSAttributedString(
          string: suffix,
          attributes: [.foregroundColor: muted, .font: NSFont.systemFont(ofSize: size - 1)]))
      name.attributedStringValue = title
    }
    if n.folder {
      arrow.image = NSImage(
        systemSymbolName: collapsed.contains(n.path) ? "chevron.right" : "chevron.down",
        accessibilityDescription: nil)
      arrow.symbolConfiguration = .init(pointSize: size * 0.72, weight: .medium)
      arrow.contentTintColor = ink
    }
    let ext = n.name.ns.pathExtension.lowercased()
    let symbol = ExplorerIcon.style(n.name, folder: false, expanded: false).symbol
    let plain = ["rs", "py", "txt", "log"].contains(ext) || symbol == "doc"
    icon.image = NSImage(
      systemSymbolName: n.folder ? "folder" : plain ? "text.alignleft" : symbol,
      accessibilityDescription: nil)
    icon.symbolConfiguration = .init(pointSize: size, weight: .regular)
    icon.contentTintColor = ink
    view.add(arrow, icon, name)
    view.toolTip = n.folder ? n.path : n.status + "  " + n.path
    view.resize = { [weak view] in
      guard let v = view else { return }
      let w = v.bounds.width
      let h = v.bounds.height
      let start = 4 + min(w * 0.4, CGFloat(row.num(3)) * size * 1.55)
      let x = start + size * 3.35
      arrow.place(start, 0, size, h)
      icon.place(start + size * 1.35, 0, size * 1.55, h)
      let height = ceil(name.intrinsicContentSize.height)
      name.place(x, floor((h - height) / 2), w - x - 8, height)
    }
    return view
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
