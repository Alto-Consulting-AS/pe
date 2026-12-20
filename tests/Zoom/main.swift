import Cocoa

// No windows or activation. Exercise the same text view as editor, diff and preview.
let application = NSApplication.shared
application.setActivationPolicy(.prohibited)
let pair = Code.make(true)
let view = pair.1
view.load("fn test() {\n    let value = 100;\n}\n")
let previous = UserDefaults.standard.object(forKey: "zoom.editor")
defer { UserDefaults.standard.set(previous, forKey: "zoom.editor") }
view.updateZoom(0)
for (k, c, want) in [
  ("@+", 0, 14), ("$@+", 0, 15), ("@=", 0, 16), ("@-", 0, 15), ("@0", 0, 13), ("@", 69, 14),
  ("@", 78, 13), ("@+", 27, 14), ("@-", 44, 13),
] {
  let delta = zoomCommand(k, UInt16(c))!
  view.updateZoom(delta)
  let font = view.textStorage!.attribute(.font, at: 1, effectiveRange: nil) as! NSFont
  precondition(font.pointSize == CGFloat(want))
}
precondition(zoomCommand("@d", 2) == nil)
print("Zoom passed for +, shifted +, =, -, 0, keypad and alternate layouts")
