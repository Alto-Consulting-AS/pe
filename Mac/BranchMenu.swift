import Cocoa

private final class BranchRowCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("BranchRowCell")
  private static let activeColor = C(0xf3be56)
  private static let ruleColor = C(0x515457)
  let rule = Surface()
  let icon = NSImageView()
  let title = label("", ink)
  let hint = label("")
  let arrow = NSImageView()
  private var depth = 0
  private var scale: CGFloat = 1
  private var nested = false
  private var isBranch = false
  private var hasHint = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = Self.reuseID
    rule.fillColor = Self.ruleColor
    add(rule, icon, title, hint, arrow)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(_ row: Row, current: String, zoom: PaneZoom) {
    let id = row.str(0)
    let kind = row.str(3)
    depth = row.num(4)
    let active = id == "refs/heads/" + current
    nested = kind == "group" && depth > 0
    isBranch = kind == "branch"
    let size = zoom.size + 1
    scale = size / 14
    title.stringValue = row.str(1)
    title.font = uiFont(size, active ? .semibold : .regular)
    let hintText = kind == "⌃9" ? kind : ""
    hasHint = !hintText.isEmpty
    hint.stringValue = hintText
    hint.font = uiFont(max(8, size - 2))
    let sym = row.str(2)
    if !sym.isEmpty {
      icon.image = symbolImage(sym, pointSize: (kind == "group" ? 10 : 13) * scale, weight: .medium)
      icon.isHidden = false
    } else {
      icon.image = nil
      icon.isHidden = true
    }
    icon.contentTintColor = active ? Self.activeColor : ink
    if isBranch {
      arrow.image = symbolImage("chevron.right", pointSize: 10 * scale, weight: .medium)
      arrow.contentTintColor = muted
      arrow.isHidden = false
      toolTip = id
    } else if nested {
      arrow.image = symbolImage("folder", pointSize: 13 * scale, weight: .regular)
      arrow.contentTintColor = ink
      arrow.isHidden = false
      toolTip = nil
    } else {
      arrow.image = nil
      arrow.isHidden = true
      toolTip = nil
    }
    rule.isHidden = id != "new" && !(kind == "group" && depth == 0)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let x = 17 + CGFloat(depth) * min(30, 20 * scale)
    let w = bounds.width
    let h = bounds.height
    rule.place(12, h - 1, w - 24, 1)
    icon.place(x, 0, 20 * scale, h)
    let start = x + (nested ? 47 : 28) * scale
    let end = isBranch ? 36 * scale : (!hasHint ? 12 : 56 * scale)
    let line = title.intrinsicContentSize.height
    title.place(start, floor((h - line) / 2), w - start - end, line)
    let hintHeight = hint.intrinsicContentSize.height
    hint.place(w - 46 * scale, floor((h - hintHeight) / 2), 40 * scale, hintHeight)
    arrow.place(nested ? x + 22 * scale : w - 30 * scale, 0, 18 * scale, h)
  }
}

final class BranchMenu: NSViewController, NSSearchFieldDelegate, NSPopoverDelegate {
  weak var project: Project?
  let popup = NSPopover(), query = NSSearchField(), list = List(.branchMenu, EditorTab.strip)
  var branches = Rows(), current = "", expanded = Set(["Local/"])
  private var note = "Loading branches…"
  static let actions = [
    ("update", "Update Project…", "arrow.down.left", ""),
    ("commit", "Commit…", "slider.horizontal.3", "⌃9"),
    ("push", "Push…", "arrow.up.right", ""),
    ("new", "New Branch…", "plus", ""),
    ("detach", "Checkout Tag or Revision…", "tag", ""),
  ]

  override func loadView() {
    let surface = Surface()
    view = surface
    surface.resize = { [weak self] in self?.layoutControls() }
    surface.fillColor = EditorTab.strip
    view.add(query, list)
    query.placeholderString = "Search for branches and actions"
    query.delegate = self
    applySize()
    list.table.target = self
    list.table.action = #selector(activate)
    list.table.doubleAction = nil
    list.render = { [weak self] _, row in self?.cell(row) ?? NSView() }
    list.reuse = { [weak self] table, _, row in
      guard let s = self else { return NSView() }
      let v =
        (table.makeView(withIdentifier: BranchRowCell.reuseID, owner: nil) as? BranchRowCell)
        ?? BranchRowCell(frame: .zero)
      v.configure(row, current: s.current, zoom: s.list.zoom)
      return v
    }
  }

  private func layoutControls() {
    let bounds = view.bounds
    let height = list.zoom.rowHeight + 1
    query.place(12, bounds.height - height - 12, bounds.width - 24, height)
    list.place(0, 8, bounds.width, query.frame.minY - 16)
  }

  private func applySize() {
    let zoom = list.zoom
    query.font = uiFont(zoom.size + 1)
    query.currentEditor()?.font = query.font
    let screen = project?.win.screen ?? NSScreen.main
    let available = screen?.visibleFrame.size ?? NSSize(width: 1000, height: 800)
    let size = NSSize(
      width: min(available.width - 60, max(425, 425 + (zoom.size - 13) * 19)),
      height: min(available.height - 110, max(454, 454 + (zoom.size - 13) * 10)))
    if popup.isShown { popup.contentSize = size } else { view.setFrameSize(size) }
    layoutControls()
  }

  func updateZoom(_ delta: Int) {
    list.updateZoom(delta)
    applySize()
    if list.index >= 0 { list.table.scrollRowToVisible(list.index) }
  }

  func show(_ owner: Project) {
    project = owner
    current = owner.git.title
    popup.behavior = .transient
    popup.animates = false
    popup.delegate = self
    popup.contentViewController = self
    popup.show(relativeTo: owner.git.bounds, of: owner.git, preferredEdge: .maxY)
    view.window?.makeFirstResponder(query)
    update()
    work("branches", ["p": owner.repo]) { [weak self] response in
      guard let self else { return }
      self.branches = response.rows
      self.note = response.error.isEmpty ? "No matching branches" : response.error
      self.update()
    }
  }

  func popoverDidClose(_ notification: Notification) {
    popup.contentViewController = nil
    if project?.branchMenu === self { project?.branchMenu = nil }
  }

  func controlTextDidChange(_ obj: Notification) { update() }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.moveUp(_:)): list.pick(list.index - 1)
    case #selector(NSResponder.moveDown(_:)): list.pick(list.index + 1)
    case #selector(NSResponder.insertNewline(_:)): activate()
    case #selector(NSResponder.cancelOperation(_:)): popup.close()
    default: return false
    }
    return true
  }

  func update(selecting: String? = nil) {
    let q = query.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    var rows: Rows = Self.actions.compactMap { id, name, icon, key in
      q.isEmpty || name.localizedCaseInsensitiveContains(q) ? [id, name, icon, key, 0] : nil
    }
    let local = ChangeNode("Local", "", "", "Local")
    let remote = ChangeNode("Remote", "", "", "Remote")
    for branch in branches where q.isEmpty || branch.str(1).localizedCaseInsensitiveContains(q) {
      let ref = branch.str(0)
      let name = branch.str(1)
      let root = ref.hasPrefix("refs/heads/") ? local : remote
      if root === local && name == current {
        root.children[name] = ChangeNode(name, name, ref, "Local")
        root.total += 1
      } else {
        root.add(name, status: ref)
      }
    }
    func visit(_ n: ChangeNode, _ depth: Int) {
      if n.folder {
        let open = !q.isEmpty || expanded.contains(n.key)
        rows.append([n.key, n.name, open ? "chevron.down" : "chevron.right", "group", depth])
        if open {
          if n === local, let pinned = n.children[current] { visit(pinned, depth + 1) }
          for child in n.orderedChildren where child.status != "refs/heads/" + current {
            visit(child, depth + 1)
          }
        }
      } else {
        let active = n.status == "refs/heads/" + current
        rows.append([
          n.status, n.name, active ? "tag.fill" : "arrow.triangle.branch", "branch", depth,
        ])
      }
    }
    if local.total > 0 { visit(local, 0) }
    if remote.total > 0 { visit(remote, 0) }
    if rows.isEmpty || branches.isEmpty { rows.append(["", note, "", "", 0]) }
    list.items = rows
    let target = selecting ?? "refs/heads/" + current
    list.pick(
      rows.firstIndex { $0.str(0) == target } ?? rows.firstIndex { $0.str(3) != "group" } ?? 0)
  }

  private func cell(_ row: Row) -> NSView {
    let v = BranchRowCell(frame: .zero)
    v.configure(row, current: current, zoom: list.zoom)
    return v
  }

  @objc func activate() {
    let row = list.item
    let id = row.str(0)
    guard !id.isEmpty, let p = project else { return }
    switch row.str(3) {
    case "group":
      if !expanded.insert(id).inserted { expanded.remove(id) }
      query.stringValue = ""
      update(selecting: id)
    case "branch":
      let name = String(id.dropFirst(id.hasPrefix("refs/heads/") ? 11 : 13))
      var items: [(String, () -> Void)] = []
      if id != "refs/heads/" + current {
        items.append(
          (
            "Checkout…",
            { [weak self] in
              self?.popup.close()
              p.branchAction("checkout", target: id)
            }
          ))
      }
      items.append(
        (
          "Show in Git Log",
          { [weak self] in
            self?.popup.close()
            p.logFilters.reset(reload: false)
            p.logFilters.branches = [id]
            p.setMode("Log")
          }
        ))
      items.append(
        (
          "Copy Branch Name",
          { [weak self] in
            self?.popup.close()
            copyText(name)
          }
        ))
      let rect = list.table.rect(ofRow: list.index)
      makeActionMenu(items).popUp(
        positioning: nil, at: NSPoint(x: rect.maxX - 20, y: rect.midY), in: list.table)
    default:
      popup.close()
      p.branchAction(id)
    }
  }
}

extension Project {
  func showBranches() {
    if let branchMenu {
      branchMenu.popup.close()
      return
    }
    guard !repo.isEmpty else { return }
    let menu = BranchMenu()
    branchMenu = menu
    menu.show(self)
  }

  func branchAction(_ action: String, target: String = "") {
    guard !committing, !repo.isEmpty else { return }
    if action == "commit" {
      focusChanges()
      return
    }
    var value = target
    let branch = git.title == "HEAD" ? "" : git.title
    switch action {
    case "new", "detach":
      let prompt =
        action == "new"
        ? "Create and switch to a new branch" : "Checkout a tag or commit in detached HEAD mode"
      guard let input = ask(prompt)?.trimmingCharacters(in: .whitespacesAndNewlines), !input.isEmpty
      else { return }
      value = input
    case "push":
      guard
        alert(
          "Push the committed changes on \(branch) to its configured upstream?", ["Cancel", "Push"])
          == 1
      else { return }
    case "update":
      guard
        alert("Fast-forward \(branch) from its configured upstream?", ["Cancel", "Update"]) == 1
      else { return }
    case "checkout":
      guard alert("Switch to \(target)?", ["Cancel", "Checkout"]) == 1 else { return }
    default: return
    }
    guard action == "push" || save() else { return }
    branchBusy = true
    git.isEnabled = false
    statusMessage("Running Git…")
    work(
      "branchAction",
      ["p": repo, "action": action, "target": value, "branch": branch, "head": revision]
    ) { [weak self] r in
      guard let self else { return }
      self.branchBusy = false
      self.git.isEnabled = true
      self.info()
      self.poll()
      self.refreshGit()
      if !r.error.isEmpty {
        alert(r.error)
      } else if action == "push" || action == "update" {
        alert(r.value as? String ?? "Done")
      }
    }
  }
}
