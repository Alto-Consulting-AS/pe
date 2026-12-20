import Cocoa

// Incremental blame reports one range per group, with metadata only on the
// first occurrence of a commit. Keep that representation for large files.
struct BlameRun {
  let lines: Range<Int>
  let hash: String
  let date: String
  let author: String
  let email: String
  let summary: String

  static func parse(_ output: String) -> [BlameRun] {
    var commits = [String: (String, String, String, String)]()
    let formatter = displayDateFormatter(withTime: true)
    var runs = [BlameRun]()
    var hash = ""
    var author = ""
    var date = ""
    var email = ""
    var summary = ""
    var range = 0..<0
    for line in output.split(separator: "\n") {
      if hash.isEmpty {
        let fields = line.split(separator: " ")
        guard fields.count == 4, let start = Int(fields[2]), let size = Int(fields[3]),
          start > 0, size > 0
        else { continue }
        hash = String(fields[0])
        range = (start - 1)..<(start - 1 + size)
        (author, date, email, summary) = commits[hash] ?? ("", "", "", "")
      } else if line.hasPrefix("author ") {
        author = String(line.dropFirst(7))
      } else if line.hasPrefix("author-mail ") {
        email = String(line.dropFirst(12))
      } else if line.hasPrefix("summary ") {
        summary = String(line.dropFirst(8))
      } else if line.hasPrefix("author-time "), let t = Double(line.dropFirst(12)) {
        date = formatter.string(from: Date(timeIntervalSince1970: t))
      } else if line.hasPrefix("filename ") {
        commits[hash] = (author, date, email, summary)
        let local = hash.allSatisfy { $0 == "0" }
        runs.append(
          BlameRun(
            lines: range, hash: local ? "" : hash,
            date: local ? "" : date, author: local ? "Local changes" : author, email: email,
            summary: summary))
        hash = ""
      }
    }
    return runs.sorted { $0.lines.lowerBound < $1.lines.lowerBound }
  }
}

final class Blame: NSResponder {
  weak var editor: Code?
  private var tracking: NSTrackingArea?
  private var card: NSView?
  private weak var commitLink: Button?
  private var hoverLine: Int?
  private var hoverTask: DispatchWorkItem?

  func attach(_ view: Code) {
    editor = view
    let area = NSTrackingArea(
      rect: .zero,
      options: [
        .mouseMoved, .mouseEnteredAndExited,
        .activeInKeyWindow, .inVisibleRect,
      ], owner: self, userInfo: nil)
    tracking = area
    view.addTrackingArea(area)
  }

  func detach() {
    cancel()
    if let tracking { editor?.removeTrackingArea(tracking) }
    editor = nil
  }

  func dismiss() {
    hoverTask?.cancel()
    hoverTask = nil
    card?.removeFromSuperview()
    card = nil
    hoverLine = nil
  }

  private func setCardCursor(at location: NSPoint) {
    guard let card, let commitLink else { return }
    let point = card.convert(location, from: nil)
    guard card.bounds.contains(point) else { return }
    (commitLink.frame.contains(point) ? NSCursor.pointingHand : NSCursor.arrow).set()
  }

  // NSTextView can restore its I-beam later in the same event. Recheck
  // the live position after both overlapping tracking areas have run.
  private var cursorPending = false
  override func cursorUpdate(with event: NSEvent) {
    setCardCursor(at: event.locationInWindow)
    guard !cursorPending else { return }
    cursorPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.cursorPending = false
      guard let window = self.card?.window, window.isKeyWindow else { return }
      self.setCardCursor(at: window.mouseLocationOutsideOfEventStream)
    }
  }

  override func mouseMoved(with event: NSEvent) {
    guard let editor, let host = editor.window?.contentView else { return }
    if let card {
      let cursor = host.convert(event.locationInWindow, from: nil)
      if card.frame.contains(cursor) {
        cursorUpdate(with: event)
        return
      }
      if card.frame.insetBy(dx: -3, dy: -7).contains(cursor) { return }
    }
    let point = editor.convert(event.locationInWindow, from: nil)
    let x = point.x - editor.visibleRect.minX
    guard x >= 0, x < editor.blameWidth, let lm = editor.layoutManager,
      let tc = editor.textContainer, editor.body.length > 0
    else {
      dismiss()
      return
    }
    let origin = editor.textContainerOrigin
    guard point.y >= origin.y else {
      dismiss()
      return
    }
    let g = lm.glyphIndex(for: NSPoint(x: 5, y: point.y - origin.y), in: tc)
    guard g < lm.numberOfGlyphs else {
      dismiss()
      return
    }
    let rect = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
    let i = editor.line(lm.characterIndexForGlyph(at: g))
    guard rect.minY + origin.y <= point.y, point.y < rect.maxY + origin.y,
      let run = run(at: i), !run.hash.isEmpty
    else {
      dismiss()
      return
    }
    if hoverLine == i && card != nil { return }
    dismiss()
    hoverLine = i
    let item = DispatchWorkItem { [weak self] in self?.present(run, at: point) }
    hoverTask = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.36, execute: item)
  }

  override func mouseExited(with event: NSEvent) {
    if let card, let host = card.superview,
      card.frame.contains(host.convert(event.locationInWindow, from: nil))
    {
      return
    }
    dismiss()
  }

  private func present(_ run: BlameRun, at point: NSPoint) {
    guard let editor, let host = editor.window?.contentView,
      let project = editor.delegate as? Project
    else { return }
    let cursor = host.convert(point, from: editor)
    let width = min(590, host.bounds.width - 16)
    let popup = NSView()
    popup.bg(C(0x494b4e))
    popup.layer?.cornerRadius = 9
    popup.layer?.borderWidth = 1
    popup.layer?.borderColor = C(0x595b5f).cgColor
    let caption = label("commit", ink)
    let link = Button(run.hash) { [weak self, weak project] in
      self?.dismiss()
      project?.revealCommit(run.hash)
    }
    link.bg(.clear)
    link.attributedTitle = NSAttributedString(
      string: run.hash,
      attributes: [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: accent,
      ])
    link.alignment = .left
    link.setAccessibilityLabel("Show commit in Git log")
    let author = label("Author: " + run.author + " " + run.email, ink)
    let date = label("Date: " + run.date, ink)
    let message = NSTextField(wrappingLabelWithString: String(run.summary.prefix(500)))
    message.textColor = ink
    message.font = .systemFont(ofSize: 13)
    message.maximumNumberOfLines = 3
    message.preferredMaxLayoutWidth = width - 32
    let h = min(56, max(18, message.intrinsicContentSize.height))
    let height = 90 + h
    let y = cursor.y > height + 12 ? cursor.y - height - 5 : cursor.y + 5
    popup.place(min(host.bounds.width - width - 8, max(8, cursor.x - 22)), y, width, height)
    popup.add(caption, link, author, date, message)
    caption.place(14, height - 29, 51, 18)
    let linkWidth = min(width - 78, ceil(link.attributedTitle.size().width) + 8)
    link.place(64, height - 31, linkWidth, 22)
    author.place(14, height - 47, width - 28, 18)
    date.place(14, height - 65, width - 28, 18)
    message.place(14, 12, width - 28, h)
    host.addSubview(popup)
    card = popup
    commitLink = link
    popup.addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [
          .activeInKeyWindow,
          .cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect,
        ], owner: self, userInfo: nil))
  }

  private var process: Process?
  private var generation = 0
  private(set) var runs = [BlameRun]()
  private(set) var status = "Annotating…"

  func cancel() {
    dismiss()
    generation += 1
    if let process, process.isRunning { process.terminate() }
    process = nil
  }

  func refresh(_ view: Code, delayed: Bool = false) {
    cancel()
    runs = []
    status = "Annotating…"
    view.needsDisplay = true
    let token = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + (delayed ? 0.65 : 0)) {
      [weak self, weak view] in
      guard let self, let view, self.generation == token else { return }
      let task = Process()
      self.process = task
      task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      task.currentDirectoryURL = view.file.dir.url
      task.arguments = [
        "--no-optional-locks", "--literal-pathspecs", "-c", "core.fsmonitor=false",
        "blame", "--incremental", "--contents", "-", "--", view.file.name,
      ]
      let input = Pipe()
      let output = Pipe()
      task.standardInput = input
      task.standardOutput = output
      task.standardError = FileHandle.nullDevice
      let snapshot = view.string
      DispatchQueue.global(qos: .userInitiated).async { [weak self, weak view] in
        var result = [BlameRun]()
        var message = "Git blame unavailable"
        do {
          try task.run()
          DispatchQueue.main.async { [weak self] in
            if self?.generation != token && task.isRunning { task.terminate() }
          }
          // Drain stdout concurrently with stdin so neither pipe can block the other.
          DispatchQueue.global(qos: .userInitiated).async {
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            defer { try? writer.close() }
            try? writer.write(contentsOf: Data(snapshot.utf8))
          }
          let data = output.fileHandleForReading.readDataToEndOfFile()
          task.waitUntilExit()
          if task.terminationStatus == 0 {
            result = BlameRun.parse(String(decoding: data, as: UTF8.self))
            message = ""
          }
        } catch {}
        DispatchQueue.main.async { [weak self, weak view, result, message] in
          guard let self, self.generation == token else { return }
          self.process = nil
          self.runs = result
          self.status = message
          view?.needsDisplay = true
        }
      }
    }
  }

  func run(at line: Int) -> BlameRun? {
    var lo = 0
    var hi = runs.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if runs[mid].lines.upperBound <= line { lo = mid + 1 } else { hi = mid }
    }
    return lo < runs.count && runs[lo].lines.contains(line) ? runs[lo] : nil
  }
}

extension Code {
  var blameWidth: CGFloat { blame == nil ? 0 : ceil(min(16, max(9, textSize - 2)) * 14) }
  func showBlame(_ enabled: Bool) {
    blame?.detach()
    blame = enabled ? Blame() : nil
    textContainerInset = NSSize(width: gutter, height: 9)
    blame?.attach(self)
    blame?.refresh(self)
    needsDisplay = true
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let x = convert(event.locationInWindow, from: nil).x - visibleRect.minX
    guard x >= 0, x < gutter, let project = delegate as? Project, !project.path.isEmpty
    else { return super.menu(for: event) }
    blame?.dismiss()
    let menu = NSMenu()
    menu.autoenablesItems = false
    let item = Action("Annotate with Git Blame") { [weak project] in project?.toggleBlame() }
    item.state = blame == nil ? .off : .on
    item.isEnabled = !project.large
    menu.addItem(item)
    return menu
  }

  func drawBlame(_ blame: Blame, line: Int, first: Int, x: CGFloat, y: CGFloat, height: CGFloat) {
    let width = blameWidth
    let run = blame.run(at: line)
    let local = run?.hash.isEmpty == true
    let shade =
      local
      ? C(0x263a36) : (run?.hash.first?.hexDigitValue ?? 0) % 2 == 0 ? C(0x3b3536) : C(0x32383c)
    shade.setFill()
    R(x: x, y: y, width: width, height: height).fill()
    edge.setFill()
    R(x: x + width - 1, y: y, width: 1, height: height).fill()
    let size = min(16, max(9, textSize - 2))
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    func draw(_ text: String, _ start: CGFloat, _ end: CGFloat, _ color: NSColor) {
      text.draw(
        in: R(x: x + start, y: y + 2, width: end - start, height: height),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: style,
        ])
    }
    if let run {
      if local {
        draw(run.author, 8, width - 5, green)
      } else {
        let name = run.author.split(separator: " ").last.map(String.init) ?? run.author
        draw(String(run.date.prefix(10)), 7, size * 6.5, muted)
        draw(name, size * 6.5, width - 5, muted)
      }
    } else if line == first {
      draw(blame.status, 8, width - 5, muted)
    }
  }
}

extension Project {
  func toggleBlame() {
    guard !large, !path.isEmpty else { return }
    if code.blame == nil { annotated.insert(path) } else { annotated.remove(path) }
    code.showBlame(annotated.contains(path))
  }
}
