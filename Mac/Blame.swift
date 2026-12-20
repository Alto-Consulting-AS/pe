import Cocoa

// Incremental blame reports one range per group, with metadata only on the
// first occurrence of a commit. Keep that representation for large files.
final class BlameCommit {
  static let localShade = C(0x263a36)
  static let evenShade = C(0x3b3536)
  static let oddShade = C(0x32383c)
  let hash: String
  let date: String
  let shortDate: String
  let author: String
  let shortAuthor: String
  let email: String
  let summary: String
  let shade: C

  init(hash: String, date: String, author: String, email: String, summary: String) {
    self.hash = hash
    self.date = date
    self.shortDate = String(date.prefix(10))
    self.author = author
    self.shortAuthor = author.split(separator: " ").last.map(String.init) ?? author
    self.email = email
    self.summary = summary
    self.shade =
      hash.isEmpty
      ? Self.localShade
      : (hash.first?.hexDigitValue ?? 0) % 2 == 0 ? Self.evenShade : Self.oddShade
  }
}

struct BlameRun {
  let lines: Range<Int>
  let commit: BlameCommit
  var hash: String { commit.hash }
  var date: String { commit.date }
  var author: String { commit.author }
  var shortAuthor: String { commit.shortAuthor }
  var email: String { commit.email }
  var summary: String { commit.summary }

  static func parse(_ output: String) -> [BlameRun] {
    var commits = [String: BlameCommit]()
    let formatter = displayDateFormatter(withTime: true)
    var runs = [BlameRun]()
    var hash = ""
    var existing: BlameCommit?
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
        existing = commits[hash]
        if existing == nil {
          author = ""
          date = ""
          email = ""
          summary = ""
        }
      } else if line.hasPrefix("author ") {
        author = String(line.dropFirst(7))
      } else if line.hasPrefix("author-mail ") {
        email = String(line.dropFirst(12))
      } else if line.hasPrefix("summary ") {
        summary = String(line.dropFirst(8))
      } else if line.hasPrefix("author-time "), let t = Double(line.dropFirst(12)) {
        date = formatter.string(from: Date(timeIntervalSince1970: t))
      } else if line.hasPrefix("filename ") {
        let commit: BlameCommit
        if let found = existing {
          commit = found
        } else {
          let local = hash.allSatisfy { $0 == "0" }
          commit = BlameCommit(
            hash: local ? "" : hash,
            date: local ? "" : date,
            author: local ? "Local changes" : author,
            email: email,
            summary: summary)
          commits[hash] = commit
        }
        runs.append(BlameRun(lines: range, commit: commit))
        hash = ""
        existing = nil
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
    link.bg(srgbClear)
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

private enum BlameDrawCache {
  static let style: NSMutableParagraphStyle = {
    let s = NSMutableParagraphStyle()
    s.lineBreakMode = .byTruncatingTail
    return s
  }()
  private static var cachedSize: CGFloat = -1
  private static var mutedAttrs: [NSAttributedString.Key: Any] = [:]
  private static var greenAttrs: [NSAttributedString.Key: Any] = [:]
  static func attrs(size: CGFloat, green isGreen: Bool) -> [NSAttributedString.Key: Any] {
    if cachedSize != size {
      cachedSize = size
      let font = uiFont(size)
      mutedAttrs = [.font: font, .foregroundColor: muted, .paragraphStyle: style]
      greenAttrs = [.font: font, .foregroundColor: green, .paragraphStyle: style]
    }
    return isGreen ? greenAttrs : mutedAttrs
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
    let shade = run?.commit.shade ?? BlameCommit.evenShade
    shade.setFill()
    R(x: x, y: y, width: width, height: height).fill()
    edge.setFill()
    R(x: x + width - 1, y: y, width: 1, height: height).fill()
    let size = min(16, max(9, textSize - 2))
    if let run {
      let commit = run.commit
      if commit.hash.isEmpty {
        commit.author.draw(
          in: R(x: x + 8, y: y + 2, width: width - 13, height: height),
          withAttributes: BlameDrawCache.attrs(size: size, green: true))
      } else {
        let attrs = BlameDrawCache.attrs(size: size, green: false)
        let split = size * 6.5
        commit.shortDate.draw(
          in: R(x: x + 7, y: y + 2, width: split - 7, height: height),
          withAttributes: attrs)
        commit.shortAuthor.draw(
          in: R(x: x + split, y: y + 2, width: width - 5 - split, height: height),
          withAttributes: attrs)
      }
    } else if line == first {
      blame.status.draw(
        in: R(x: x + 8, y: y + 2, width: width - 13, height: height),
        withAttributes: BlameDrawCache.attrs(size: size, green: false))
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
