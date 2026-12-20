import Cocoa

final class LogChoices: NSViewController, NSSearchFieldDelegate, NSPopoverDelegate {
  let query = NSSearchField(), list = List(.results, base), note = label("Loading…")
  let popup = NSPopover()
  var options = Rows(), selected = Set<String>()
  var apply: ((Set<String>) -> Void)?
  override func loadView() {
    view = NSView(frame: R(x: 0, y: 0, width: 370, height: 335))
    let clear = Button("Clear") { [weak self] in
      self?.selected.removeAll()
      self?.finish()
    }
    let done = Button("Apply") { [weak self] in self?.finish() }
    done.bg(C(0x285ca5))
    view.add(query, list, note, clear, done)
    query.place(10, 296, 350, 28)
    query.delegate = self
    list.place(0, 45, 370, 241)
    note.place(12, 13, 202, 18)
    clear.place(216, 9, 64, 27)
    done.place(287, 9, 73, 27)
    list.render = { [weak self] _, row in
      let checked = self?.selected.contains(row.str(0)) == true
      let text = label((checked ? "  ✓   " : "        ") + row.str(1), checked ? accent : ink)
      text.toolTip = row.str(1)
      return text
    }
    let choiceID = NSUserInterfaceItemIdentifier("LogChoiceCell")
    list.reuse = { [weak self] table, _, row in
      let checked = self?.selected.contains(row.str(0)) == true
      let text: NSTextField
      if let reused = table.makeView(withIdentifier: choiceID, owner: nil) as? NSTextField {
        text = reused
      } else {
        text = label("", ink)
        text.identifier = choiceID
      }
      text.stringValue = (checked ? "  ✓   " : "        ") + row.str(1)
      text.textColor = checked ? accent : ink
      text.toolTip = row.str(1)
      return text
    }
    list.table.target = self
    list.table.action = #selector(toggle)
    list.table.doubleAction = nil
  }
  func show(
    _ button: Button, repo: String, branches: Bool, selection: Set<String>,
    apply: @escaping (Set<String>) -> Void
  ) {
    selected = selection
    self.apply = apply
    popup.delegate = self
    popup.behavior = .transient
    popup.animates = false
    popup.contentViewController = self
    popup.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    query.placeholderString = branches ? "Find a branch" : "Find a name or email"
    view.window?.makeFirstResponder(query)
    work(branches ? "branches" : "authors", ["p": repo]) { [weak self] response in
      guard let s = self else { return }
      s.options = response.rows
      if branches { s.options.insert(["HEAD", "HEAD  ·  Current branch"], at: 0) }
      s.update()
      if !response.error.isEmpty {
        s.note.stringValue = response.error
        s.note.toolTip = response.error
      }
    }
  }
  func update() {
    let q = query.stringValue
    list.items = options.filter { q.isEmpty || $0.str(1).localizedCaseInsensitiveContains(q) }
    list.pick(0)
    note.stringValue =
      String(selected.count) + " selected  ·  " + String(list.items.count) + " matches"
  }
  func controlTextDidChange(_ obj: Notification) { update() }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.moveDown(_:)): list.pick(list.index + 1)
    case #selector(NSResponder.moveUp(_:)): list.pick(list.index - 1)
    case #selector(NSResponder.insertNewline(_:)):
      if !list.item.isEmpty {
        toggle()
        finish()
      }
    case #selector(NSResponder.cancelOperation(_:)): popup.close()
    default: return false
    }
    return true
  }
  @objc func toggle() {
    guard !list.item.isEmpty else { return }
    let id = list.item.str(0)
    if !selected.insert(id).inserted { selected.remove(id) }
    let i = list.index
    list.table.reloadData(forRowIndexes: IndexSet(integer: i), columnIndexes: IndexSet(integer: 0))
    note.stringValue =
      String(selected.count) + " selected  ·  " + String(list.items.count) + " matches"
  }
  func popoverDidClose(_ notification: Notification) { popup.contentViewController = nil }
  func finish() {
    popup.close()
    apply?(selected)
  }
}

final class LogFilters: Surface {
  private var widths: [CGFloat] = [86, 68, 69, 76]
  var minimumWidth: CGFloat { widths.reduce(60, +) }
  func setTextSize(_ size: CGFloat) {
    let font = uiFont(size)
    widths = [
      (branchButton, "Branch"), (userButton, "User"), (dateButton, "Date"), (pathButton, "Paths"),
    ].map { button, title in
      button.font = font
      return ceil((title as NSString).size(withAttributes: [.font: font]).width) + 36
    }
    needsLayout = true
  }
  weak var project: Project?
  var branches = Set<String>(), authors = Set<String>(), paths = Set<String>()
  var since: Date?, until: Date?, dateLabel = "", order = ""
  weak var chooser: LogChoices?
  let ticket = UUID().uuidString
  lazy var branchButton = Button("Branch") { [weak self] in self?.chooseList(true) }
  lazy var userButton = Button("User") { [weak self] in self?.chooseList(false) }
  lazy var dateButton = Button("Date") { [weak self] in self?.dates() }
  lazy var pathButton = Button("Paths") { [weak self] in self?.pathMenu() }
  lazy var sortButton = Button("") { [weak self] in self?.sortMenu() }
  lazy var clearButton = Button("") { [weak self] in self?.reset() }
  var args: Dict {
    var values: Dict = [
      "branches": branches.sorted(), "authors": authors.sorted(), "paths": paths.sorted(),
      "order": order, "ticket": ticket,
    ]
    if let since { values["since"] = Int(since.timeIntervalSince1970) }
    if let until { values["until"] = Int(until.timeIntervalSince1970) - 1 }
    return values
  }
  override init(frame: R) {
    super.init(frame: frame)
    let chevron = symbolImage("chevron.down", pointSize: 9, weight: .medium)
    let font14 = uiFont(14)
    for button in [branchButton, userButton, dateButton, pathButton] {
      button.image = chevron
      button.imagePosition = .imageTrailing
      button.font = font14
      button.cell?.lineBreakMode = .byTruncatingMiddle
      addSubview(button)
    }
    sortButton.image = symbolImage("arrow.up.arrow.down", pointSize: 13)
    clearButton.image = symbolImage("xmark.circle", pointSize: 13)
    clearButton.toolTip = "Clear all filters"
    add(sortButton, clearButton)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    let history = project?.mode == "History"
    let groups: [(Button, String, [String])] = [
      (
        branchButton, "Branch",
        branches.sorted().map {
          $0.replacingOccurrences(of: "refs/heads/", with: "").replacingOccurrences(
            of: "refs/remotes/", with: "")
        }
      ),
      (userButton, "User", authors.sorted()),
      (dateButton, "Date", dateLabel.isEmpty ? [] : [dateLabel]),
      (pathButton, "Paths", history ? [] : paths.sorted()),
    ]
    var x: CGFloat = 0
    let activeCount = groups.filter { !$0.2.isEmpty }.count
    let extra = max(0, (bounds.width - minimumWidth) / CGFloat(max(1, activeCount)))
    for (i, g) in groups.enumerated() {
      let (button, name, values) = g
      let active = !values.isEmpty
      let width: CGFloat = widths[i] + (active ? min(i == 2 ? 144 : 90, extra) : 0)
      let caption = values.count > 1 ? name + " (\(values.count))" : values.first ?? name
      let fits =
        (caption as NSString).size(withAttributes: [.font: button.font!]).width + 25 <= width
      button.title = (fits ? caption : name) + " "
      button.toolTip = active ? values.joined(separator: "\n") : name
      button.bg(active ? C(0x354c68) : chrome)
      button.contentTintColor = active ? C(0xc0dcff) : ink
      button.place(x, 6, width - 4, bounds.height - 12)
      x += width
    }
    pathButton.isEnabled = !history
    if history { pathButton.toolTip = "File History already follows one path" }
    sortButton.place(x, 6, 28, bounds.height - 12)
    sortButton.toolTip =
      "Order by "
      + (order == "topo" ? "topology" : order == "author" ? "author date" : "commit date")
    sortButton.contentTintColor = order.isEmpty ? muted : accent
    clearButton.place(x + 30, 6, 28, bounds.height - 12)
    clearButton.isHidden =
      branches.isEmpty && authors.isEmpty && paths.isEmpty && since == nil && until == nil
      && project?.filter.stringValue.isEmpty != false && order.isEmpty
  }
  func changed() {
    needsLayout = true
    project?.reloadLogFilters()
  }
  func reset(reload: Bool = true) {
    branches = []
    authors = []
    paths = []
    since = nil
    until = nil
    dateLabel = ""
    order = ""
    project?.filter.stringValue = ""
    needsLayout = true
    if reload { changed() }
  }
  func chooseList(_ branch: Bool) {
    guard let p = project, !p.repo.isEmpty else { return }
    chooser?.popup.close()
    let c = LogChoices()
    chooser = c
    c.show(
      branch ? branchButton : userButton, repo: p.repo, branches: branch,
      selection: branch ? branches : authors
    ) { [weak self] values in
      if branch { self?.branches = values } else { self?.authors = values }
      self?.changed()
    }
  }
  func menuAt(_ button: Button, _ choices: [(String, Bool, () -> Void)]) {
    let m = NSMenu()
    for (name, checked, run) in choices {
      let item = Action(name, run)
      item.state = checked ? .on : .off
      m.addItem(item)
    }
    m.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
  }
  func sortMenu() {
    menuAt(
      sortButton,
      [("Commit date", ""), ("Author date", "author"), ("Topological", "topo")].map { label, key in
        (
          label, order == key,
          {
            self.order = key
            self.changed()
          }
        )
      })
  }
  func dates() {
    var items = [(String, Bool, () -> Void)]()
    for (name, days) in [
      ("Any date", 0), ("Today", 1), ("Last 7 days", 7), ("Last 30 days", 30), ("Last 90 days", 90),
    ] {
      items.append(
        (
          name, days == 0 ? since == nil : name == dateLabel,
          {
            let cal = Calendar.current
            self.since =
              days == 0
              ? nil : cal.date(byAdding: .day, value: 1 - days, to: cal.startOfDay(for: Date()))
            self.until = nil
            self.dateLabel = days == 0 ? "" : name
            self.changed()
          }
        ))
    }
    items.append(("Custom range…", until != nil, { self.customRange() }))
    menuAt(dateButton, items)
  }
  func customRange() {
    let dialog = NSAlert()
    dialog.messageText = "Filter by commit date"
    let v = NSView(frame: R(x: 0, y: 0, width: 300, height: 72))
    let cal = Calendar.current
    let start = NSDatePicker()
    let end = NSDatePicker()
    for (field, y, name) in [(start, CGFloat(38), "From"), (end, CGFloat(4), "Through")] {
      // NSDatePicker takes its numeric field widths and separators from its locale.
      // This uses two-digit days and months, dot separators and a four-digit year.
      field.locale = Locale(identifier: "uk_UA")
      field.datePickerElements = .yearMonthDay
      field.datePickerStyle = .textFieldAndStepper
      let title = label(name, ink)
      title.place(0, y + 5, 78, 18)
      field.place(80, y, 215, 27)
      v.add(title, field)
    }
    start.dateValue = since ?? cal.date(byAdding: .day, value: -6, to: Date())!
    end.dateValue = until?.addingTimeInterval(-1) ?? Date()
    dialog.accessoryView = v
    dialog.addButton(withTitle: "Apply")
    dialog.addButton(withTitle: "Cancel")
    guard dialog.runModal() == .alertFirstButtonReturn else { return }
    let from = cal.startOfDay(for: start.dateValue)
    let last = cal.startOfDay(for: end.dateValue)
    guard from <= last else {
      alert("The start date must precede or match the end date.")
      return
    }
    since = from
    until = cal.date(byAdding: .day, value: 1, to: last)
    let fmt = displayDateFormatter()
    dateLabel = fmt.string(from: from) + " – " + fmt.string(from: last)
    changed()
  }
  func pathMenu() {
    guard let p = project, !p.repo.isEmpty else { return }
    var items: [(String, Bool, () -> Void)] = [
      (
        "All paths", paths.isEmpty,
        {
          self.paths = []
          self.changed()
        }
      )
    ]
    var available = paths
    for path in [p.path, p.tree.item.str(0)] where path.hasPrefix(p.repo + "/") {
      available.insert(path.rel(p.repo))
    }
    for path in available.sorted() {
      items.append(
        (
          path, paths.contains(path),
          {
            if !self.paths.insert(path).inserted { self.paths.remove(path) }
            self.changed()
          }
        ))
    }
    items.append(
      (
        "Choose files or folders…", false,
        {
          let panel = NSOpenPanel()
          panel.directoryURL = p.repo.url
          panel.canChooseDirectories = true
          panel.canChooseFiles = true
          panel.allowsMultipleSelection = true
          guard panel.runModal() == .OK else { return }
          let selected = panel.urls.map { $0.path }
          guard selected.allSatisfy({ $0.hasPrefix(p.repo + "/") || $0 == p.repo }) else {
            alert("Choose paths inside this Git repository.")
            return
          }
          if selected.contains(p.repo) {
            self.paths = []
          } else {
            self.paths.formUnion(selected.map { $0.rel(p.repo) })
          }
          self.changed()
        }
      ))
    items.append(
      (
        "Enter historical path…", false,
        {
          guard let path = ask("Repository-relative file or folder"), !path.isEmpty else { return }
          guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
            alert("Enter a path relative to the repository.")
            return
          }
          self.paths.insert(path)
          self.changed()
        }
      ))
    menuAt(pathButton, items)
  }
}
