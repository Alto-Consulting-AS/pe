import Cocoa

// Internal positions match Code.starts and the status bar's UTF-16 offsets.
struct LinePosition: Equatable {
  let line: Int
  let column: Int
  var display: String { "\(line + 1):\(column + 1)" }

  static func parse(_ input: String, currentLine: Int) -> Self? {
    let parts = input.components(separatedBy: ":").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count <= 2 else { return nil }
    func index(_ value: String) -> Int? {
      guard value.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(value), n > 0 else { return nil }
      return n - 1
    }
    let line = parts[0].isEmpty && parts.count == 2 ? currentLine : index(parts[0])
    let column = parts.count == 1 ? 0 : index(parts[1])
    guard let line, let column else { return nil }
    return Self(line: line, column: column)
  }
}

extension Code {
  var caretPosition: LinePosition {
    let pos = selectedRange().location
    let row = line(pos)
    return LinePosition(line: offset + row, column: pos - starts[row])
  }

  func goTo(_ position: LinePosition) {
    let range = range(position.line)
    var end = NSMaxRange(range)
    if end > range.location && body.character(at: end - 1) == 10 {
      end -= 1
      if end > range.location && body.character(at: end - 1) == 13 { end -= 1 }
    }
    var target = range.location + min(position.column, end - range.location)
    if target < end {
      target = body.rangeOfComposedCharacterSequence(at: target).location
    }
    jump(position.line, target - range.location)
  }
}

final class GoToLinePanel: NSPanel, NSTextFieldDelegate {
  let field = NSTextField()
  let confirm = NSButton()
  private var current: LinePosition
  private static weak var recent: GoToLinePanel?
  private weak var expiry: Timer?

  // Reuse AppKit's window and field editor during rapid jumps only.
  static func prompt(at position: LinePosition, over owner: NSWindow) -> LinePosition? {
    let panel = recent ?? GoToLinePanel(position)
    recent = nil
    panel.expiry?.invalidate()
    panel.current = position
    panel.field.stringValue = position.display
    panel.confirm.isEnabled = true
    let result = panel.run(over: owner)
    panel.makeFirstResponder(nil)
    panel.undoManager?.removeAllActions()
    recent = panel
    panel.expiry = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [panel] _ in
      panel.close()
    }
    return result
  }

  init(_ current: LinePosition) {
    self.current = current
    super.init(contentRect: R(x: 0, y: 0, width: 400, height: 174),
               styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
    isReleasedWhenClosed = false
    isMovableByWindowBackground = true
    title = "Go to Line:Column"
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    backgroundColor = EditorTab.strip
    appearance = NSAppearance(named: .darkAqua)
    let caption = label(title, C(0xbfc1c4))
    caption.font = uiFont(12, .semibold)
    caption.place(82, 147, 290, 18)
    let prompt = label("[Line] [:column]:", C(0xc7c9cb))
    prompt.font = uiFont(18)
    prompt.place(18, 90, 150, 26)
    field.stringValue = current.display
    field.font = uiFont(18)
    field.textColor = srgbWhite
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.setAccessibilityLabel("Line and column")
    field.delegate = self
    field.target = self
    field.action = #selector(accept)
    let box = NSView(frame: R(x: 172, y: 84, width: 196, height: 42))
    box.bg(C(0x45494a))
    box.layer?.borderColor = C(0x39618a).cgColor
    box.layer?.borderWidth = 4
    box.layer?.cornerRadius = 3
    field.place(10, 9, 176, 24)
    box.addSubview(field)
    initialFirstResponder = field
    let cancel = NSButton()
    for button in [cancel, confirm] {
      let primary = button === confirm
      button.title = primary ? "OK" : "Cancel"
      button.isBordered = false
      button.font = uiFont(18)
      button.contentTintColor = C(0xc7c9cb)
      button.bg(primary ? C(0x365880) : C(0x4c5052))
      button.layer?.cornerRadius = 5
      button.layer?.borderWidth = 1
      button.layer?.borderColor = C(primary ? 0x53789e : 0x636668).cgColor
      button.place(primary ? 269 : 143, 17, 108, 36)
      button.target = self
      button.action = primary ? #selector(accept) : #selector(dismissPanel)
      button.keyEquivalent = primary ? "\r" : "\u{1b}"
    }
    contentView?.add(caption, prompt, box, cancel, confirm)
  }

  private var destination: LinePosition? {
    LinePosition.parse(field.stringValue, currentLine: current.line)
  }

  func controlTextDidChange(_ notification: Notification) {
    confirm.isEnabled = destination != nil
  }

  @objc private func accept() {
    guard destination != nil else { NSSound.beep(); field.selectText(nil); return }
    NSApp.stopModal(withCode: .OK)
  }
  @objc private func dismissPanel() { NSApp.stopModal(withCode: .cancel) }
  override func cancelOperation(_ sender: Any?) { dismissPanel() }
  override func performClose(_ sender: Any?) { dismissPanel() }

  func run(over owner: NSWindow) -> LinePosition? {
    setFrameOrigin(NSPoint(x: owner.frame.midX - frame.width / 2,
                           y: owner.frame.midY - frame.height / 2))
    makeFirstResponder(field)
    field.selectText(nil)
    defer { orderOut(nil) }
    return NSApp.runModal(for: self) == .OK ? destination : nil
  }
}
