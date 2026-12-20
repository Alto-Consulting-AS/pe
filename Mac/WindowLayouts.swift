import Cocoa

struct DisplaySetup: Equatable {
  struct Screen: Equatable {
    let id: String
    let frame: NSRect
    let visible: NSRect
  }

  let screens: [Screen]
  var key: String { screens.map(\.id).sorted().joined(separator: "+") }

  static func current() -> DisplaySetup {
    let screens = NSScreen.screens.compactMap { screen -> Screen? in
      guard
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
      else { return nil }
      let id = number.uint32Value
      let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
      let name = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? "display-\(id)"
      return Screen(id: name, frame: screen.frame, visible: screen.visibleFrame)
    }
    return DisplaySetup(screens: screens)
  }

  func screen(for rect: NSRect) -> Screen? {
    func area(_ screen: Screen) -> CGFloat {
      let hit = screen.frame.intersection(rect)
      return hit.isNull ? 0 : hit.width * hit.height
    }
    return screens.max { area($0) < area($1) }
  }

  // Anchor to the display, not the global desktop origin, which can change
  // when the menu bar moves to a different monitor.
  func placement(_ frame: NSRect) -> Dict {
    guard let screen = screen(for: frame) else { return [:] }
    return [
      "display": screen.id, "frame": NSStringFromRect(frame),
      "screen": NSStringFromRect(screen.visible),
    ]
  }

  func restored(_ saved: Dict?, fallback: NSRect) -> NSRect {
    var rect = fallback
    var target = screen(for: rect)
    if let saved, let id = saved["display"] as? String,
      let screen = screens.first(where: { $0.id == id }),
      let frame = saved["frame"] as? String, let visible = saved["screen"] as? String
    {
      let old = NSRectFromString(visible)
      let original = NSRectFromString(frame)
      if old.width > 0 && old.height > 0 && original.width > 0 && original.height > 0 {
        target = screen
        let sx = screen.visible.width / old.width
        let sy = screen.visible.height / old.height
        rect = NSRect(
          x: screen.visible.minX + (original.minX - old.minX) * sx,
          y: screen.visible.minY + (original.minY - old.minY) * sy,
          width: original.width * sx, height: original.height * sy)
      }
    }
    guard let bounds = target?.visible, !bounds.isEmpty else { return fallback }
    rect.size.width = min(rect.width, bounds.width)
    rect.size.height = min(rect.height, bounds.height)
    rect.origin.x = max(bounds.minX, min(rect.minX, bounds.maxX - rect.width))
    rect.origin.y = max(bounds.minY, min(rect.minY, bounds.maxY - rect.height))
    return rect.integral
  }
}

final class WindowLayouts {
  private(set) var setup: DisplaySetup
  private let defaults: UserDefaults
  private let displays: () -> DisplaySetup
  private var transition: DispatchWorkItem?
  private var applying = false
  private var pending = [String: DispatchWorkItem]()

  init(
    defaults: UserDefaults = .standard,
    displays: @escaping () -> DisplaySetup = DisplaySetup.current
  ) {
    self.defaults = defaults
    self.displays = displays
    setup = displays()
    // The previous release kept a single custom diff frame. Only inherit it
    // on the setup where the user first launches the updated app.
    if !setup.screens.isEmpty, defaults.string(forKey: "layout.legacySetup") == nil {
      defaults.set(setup.key, forKey: "layout.legacySetup")
    }
  }

  private func key(_ id: String) -> String { "layout.\(setup.key).\(id)" }
  func value(_ id: String) -> Dict? { defaults.dictionary(forKey: key(id)) }

  func save(_ window: NSWindow, id: String, panels: Dict = [:]) {
    pending.removeValue(forKey: id)?.cancel()
    guard !applying, transition == nil, !setup.screens.isEmpty,
      !window.styleMask.contains(.fullScreen),
      !window.isMiniaturized, displays() == setup
    else { return }
    var data = setup.placement(window.frame)
    data.merge(panels) { _, new in new }
    defaults.set(data, forKey: key(id))
  }

  func schedule(_ window: NSWindow, id: String, panels: Dict = [:]) {
    guard !applying, transition == nil, window.isVisible, !window.inLiveResize else { return }
    pending[id]?.cancel()
    let work = DispatchWorkItem { [weak self, weak window] in
      guard let window else { return }
      self?.save(window, id: id, panels: panels)
    }
    pending[id] = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
  }

  func restore(_ window: NSWindow, id: String, fallback: NSRect) {
    guard !window.styleMask.contains(.fullScreen) else { return }
    let saved = value(id)
    var initial = fallback
    if saved == nil, id.hasPrefix("diff."),
      defaults.string(forKey: "layout.legacySetup") == setup.key,
      let old = defaults.string(forKey: "NSWindow Frame dEditDiff")
    {
      window.setFrame(from: old)
      initial = window.frame
    }
    var rect = setup.restored(saved, fallback: initial)
    if rect.width < window.minSize.width || rect.height < window.minSize.height {
      rect.size.width = max(rect.width, window.minSize.width)
      rect.size.height = max(rect.height, window.minSize.height)
      rect = setup.restored(nil, fallback: rect)
    }
    window.setFrame(rect, display: window.isVisible)
  }

  // Docking can emit several notifications while macOS shifts the windows.
  // Never write those transient frames into the outgoing layout.
  func displaysChanged(_ application: Application) {
    transition?.cancel()
    let work = DispatchWorkItem { [weak self, weak application] in
      guard let self, let application else { return }
      self.transition = nil
      self.switchSetup(
        application.projects, search: application.visiblePalette)
    }
    transition = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
  }

  func switchSetup(_ projects: [Project], search: ActionPalette? = nil) {
    let next = displays()
    guard !next.screens.isEmpty, next != setup else { return }
    for work in pending.values { work.cancel() }
    pending.removeAll()
    setup = next
    applying = true
    for p in projects {
      p.restoreLayout(self)
      if let d = p.difference {
        restore(d.win, id: d.layoutID, fallback: p.win.frame)
      }
      if let f = p.finder {
        restore(f.win, id: f.layoutID, fallback: f.centered(over: p.win.frame))
      }
    }
    search?.restoreLayout(self)
    applying = false
    // Seed a new display profile even if the user never drags a window there.
    for p in projects where value(p.prefs) == nil {
      save(p.win, id: p.prefs, panels: p.panelSizes)
    }
  }
}

extension Project {
  var panelSizes: Dict { ["side": side, "bottom": bottom] }

  func restoreLayout(_ layouts: WindowLayouts) {
    if let config = layouts.value(prefs) {
      side = config["side"] as? CGFloat ?? 295
      bottom = config["bottom"] as? CGFloat ?? 240
    }
    restoreAfterFullScreen = win.styleMask.contains(.fullScreen)
    layouts.restore(win, id: prefs, fallback: win.frame)
    layout()
  }

  func scheduleLayout() {
    if !restoreAfterFullScreen { app.layouts.schedule(win, id: prefs, panels: panelSizes) }
  }
  func windowDidExitFullScreen(_ notification: Notification) {
    if restoreAfterFullScreen { restoreLayout(app.layouts) }
  }
  func windowDidMove(_ notification: Notification) { scheduleLayout() }
  func windowDidResize(_ notification: Notification) { scheduleLayout() }
  func windowDidEndLiveResize(_ notification: Notification) { scheduleLayout() }
}

extension Finder {
  var layoutID: String { "find." + (project?.prefs ?? "") }
  func centered(over frame: NSRect) -> NSRect {
    NSRect(
      x: frame.midX - win.frame.width / 2, y: frame.midY - win.frame.height / 2,
      width: win.frame.width, height: win.frame.height)
  }
  func windowDidMove(_ notification: Notification) { app.layouts.schedule(win, id: layoutID) }
  func windowDidResize(_ notification: Notification) { app.layouts.schedule(win, id: layoutID) }
  func windowDidEndLiveResize(_ notification: Notification) {
    app.layouts.schedule(win, id: layoutID)
  }
}
