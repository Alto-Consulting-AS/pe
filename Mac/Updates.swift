import Cocoa

struct UpdateError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

// A running build may have moved with its checkout, or be on a read-only DMG.
// Never replace an unrelated app or a different installation that changed mid-download.
struct PEInstallation {
  let url: URL
  let inode: UInt64
  let commit: String?

  init?(_ url: URL) {
    guard url.lastPathComponent == "PE.app",
      let attrs = try? fm.attributesOfItem(atPath: url.path),
      attrs[.type] as? FileAttributeType == .typeDirectory,
      let number = attrs[.systemFileNumber] as? NSNumber,
      fm.isWritableFile(atPath: url.deletingLastPathComponent().path),
      fm.isExecutableFile(atPath: url.appendingPathComponent("Contents/MacOS/PE").path),
      let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      info["CFBundleIdentifier"] as? String == "local.dpe.Editor",
      info["CFBundleExecutable"] as? String == "PE"
    else { return nil }
    self.url = url
    inode = number.uint64Value
    commit = info["PECommit"] as? String
  }

  static func resolve(launch: URL, current: String?,
                      home: URL = fm.homeDirectoryForCurrentUser,
                      system: URL = URL(fileURLWithPath: "/Applications")) throws -> PEInstallation {
    let personal = home.appendingPathComponent("Applications/PE.app")
    let shared = system.appendingPathComponent("PE.app")
    let candidates = launch.standardizedFileURL.path == shared.path ? [shared, personal] : [personal, shared]
    for url in candidates {
      guard let target = PEInstallation(url) else { continue }
      if let current, let installed = target.commit, current != installed {
        throw UpdateError("Another PE build is installed at " + url.path + ". Open that copy to check for updates.")
      }
      return target
    }
    throw UpdateError("No writable PE installation found. Install PE.app in ~/Applications and open it there.")
  }

  func validate() throws {
    guard let found = PEInstallation(url), found.inode == inode, found.commit == commit else {
      throw UpdateError("PE changed during the download. Reopen the installed copy and check again.")
    }
  }
}

struct PERelease: Equatable {
  static let repo = "Alto-Consulting-AS/pe"
  enum Channel: String { case latest = "Latest", stable = "Stable" }
  let sha: String
  let tag: String
  let channel: Channel
  private var version: String?
  var label: String { version ?? (channel == .latest ? "development build" : tag) }

  static func version(in title: String) -> String? {
    guard let range = title.range(
      of: #"(?<=^PE )[0-9]{4}\.(0[1-9]|1[0-2])\.[1-9][0-9]*(?= |$)"#, options: .regularExpression)
    else { return nil }
    return String(title[range])
  }

  init(sha: String, channel: Channel, stableTag: String = "") throws {
    guard sha.count == 40, sha.allSatisfy({ $0.isASCII && $0.isHexDigit }),
      channel == .latest || stableTag.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
    else { throw UpdateError("Unexpected PE release metadata.") }
    self.sha = sha
    self.channel = channel
    tag = channel == .latest ? "build-" + sha : stableTag
  }

  // Never resolve programs or CLI configuration relative to the open project.
  @discardableResult static func run(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.currentDirectoryURL = fm.homeDirectoryForCurrentUser
    process.arguments = arguments
    var env = ProcessInfo.processInfo.environment
    env["GH_PROMPT_DISABLED"] = "1"
    env["GH_HOST"] = "github.com"
    env["GH_NO_UPDATE_NOTIFIER"] = "1"
    process.environment = env
    process.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let timeout = DispatchWorkItem { [weak process] in
      if let process, process.isRunning { process.terminate() }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: timeout)
    defer { timeout.cancel() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard process.terminationStatus == 0 else {
      throw UpdateError(result.isEmpty ? "Update command failed." : String(result.prefix(500)))
    }
    return result
  }

  @discardableResult static func gh(_ args: [String]) throws -> String {
    let paths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", NSHomeDirectory() + "/.local/bin/gh"]
    guard let path = paths.first(where: { fm.isExecutableFile(atPath: $0) }) else {
      throw UpdateError("Install GitHub CLI (gh) and sign in with gh auth login to update PE.")
    }
    return try run(path, args)
  }

  static func check(_ channel: Channel, current: String) throws -> PERelease? {
    let api = "repos/" + repo
    let tag = channel == .latest ? "latest-build" :
      try gh(["api", api + "/releases/latest", "--jq", ".tag_name"])
    let sha = channel == .latest
      ? try gh(["api", api + "/git/ref/tags/latest-build", "--jq", ".object.sha"])
      : try gh(["api", api + "/commits/" + tag, "--jq", ".sha"])
    var candidate = try PERelease(sha: sha, channel: channel, stableTag: tag)
    guard current != sha else { return nil }
    if !current.isEmpty {
      let comparison = try gh(["api", api + "/compare/" + current + "..." + sha + "?per_page=1",
                               "--jq", ".status"])
      guard comparison == "ahead" else { return nil }
    }
    let name = try gh(["api", api + "/releases/tags/" + candidate.tag, "--jq", ".name"])
    candidate.version = version(in: name)
    if candidate.version == nil {
      // Releases published before PE included the run number in its title.
      let route = api + "/actions/workflows/release.yml/runs?head_sha=" + sha + "&status=success&per_page=1"
      if let value = try? gh(["api", route, "--jq",
          #".workflow_runs[0] | .created_at[0:7] + "-" + (.run_number | tostring)"#]) {
        candidate.version = version(in: "PE " + value.replacingOccurrences(of: "-", with: "."))
      }
    }
    return candidate
  }

  func stage(for destination: URL, progress: @escaping (String) -> Void) throws -> URL {
    guard #available(macOS 15.0, *) else {
      throw UpdateError("PE release builds require macOS 15 or later.")
    }
    let parent = destination.deletingLastPathComponent()
    guard destination.lastPathComponent == "PE.app", fm.isWritableFile(atPath: parent.path),
      (try destination.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true
    else { throw UpdateError("Move PE.app into a writable Applications folder before updating.") }
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: temp) }
    let dmg = temp.appendingPathComponent("PE.dmg").path
    try Self.gh(["release", "download", tag, "-R", Self.repo, "-p", "PE.dmg", "-D", temp.path])
    progress("Verifying…")
    try Self.gh(["attestation", "verify", dmg, "-R", Self.repo,
                 "--signer-workflow", Self.repo + "/.github/workflows/release.yml",
                 "--source-ref", channel == .latest ? "refs/heads/main" : "refs/tags/" + tag,
                 "--source-digest", sha, "--deny-self-hosted-runners"])
    let mount = temp.appendingPathComponent("volume")
    try fm.createDirectory(at: mount, withIntermediateDirectories: false)
    try Self.run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-mountpoint", mount.path, dmg])
    defer { _ = try? Self.run("/usr/bin/hdiutil", ["detach", mount.path]) }
    let folder = parent.appendingPathComponent(".PE-update-" + UUID().uuidString)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let staged = folder.appendingPathComponent("PE.app")
    do {
      try Self.run("/usr/bin/ditto", [mount.appendingPathComponent("PE.app").path, staged.path])
      try Self.run("/usr/bin/codesign", ["--verify", "--strict", "--deep", staged.path])
      let info = try Data(contentsOf: staged.appendingPathComponent("Contents/Info.plist"))
      guard let values = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
        values["CFBundleIdentifier"] as? String == "local.dpe.Editor",
        values["CFBundleExecutable"] as? String == "PE",
        values["PECommit"] as? String == sha, values["PERelease"] as? String == tag
      else { throw UpdateError("The downloaded app does not match the selected PE release.") }
      return staged
    } catch {
      try? fm.removeItem(at: folder)
      throw error
    }
  }

  static func swap(_ installed: URL, _ staged: URL) throws {
    guard renamex_np(installed.path, staged.path, UInt32(RENAME_SWAP)) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
  }
}

final class Updates: NSObject {
  private let defaults = UserDefaults.standard
  private var channel = PERelease.Channel(rawValue: UserDefaults.standard.string(forKey: "updateChannel") ?? "") ?? .latest
  private var checking = false, showResult = false
  private(set) var available: PERelease?
  private(set) var progress: String?
  private var staged: URL?
  private var installation: PEInstallation?

  func restartDestination() throws -> URL {
    if let installation {
      try installation.validate()
      return installation.url
    }
    let launch = Bundle.main.bundleURL
    if fm.isExecutableFile(atPath: launch.appendingPathComponent("Contents/MacOS/PE").path) {
      return launch
    }
    return try PEInstallation.resolve(launch: launch, current: nil).url
  }
  private let channels = NSMenu(title: "Update Channel")
  private var timer: Timer?

  func addMenu(to menu: NSMenu) {
    menu.addItem(withTitle: "Check for Updates…", action: #selector(manual), keyEquivalent: "").target = self
    let parent = menu.addItem(withTitle: channels.title, action: nil, keyEquivalent: "")
    parent.submenu = channels
    channels.removeAllItems()
    for item in [PERelease.Channel.latest, .stable] {
      let choice = channels.addItem(withTitle: item.rawValue, action: #selector(selectChannel(_:)), keyEquivalent: "")
      choice.target = self
      choice.state = item == channel ? .on : .off
    }
    if let previous = defaults.url(forKey: "previousPE"), fm.fileExists(atPath: previous.path) {
      menu.addItem(withTitle: "Show Previous Version in Finder", action: #selector(reveal), keyEquivalent: "").target = self
    }
  }

  @objc private func reveal() {
    if let url = defaults.url(forKey: "previousPE") {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    }
  }

  @objc private func selectChannel(_ sender: NSMenuItem) {
    guard let choice = PERelease.Channel(rawValue: sender.title), progress == nil else { return }
    if checking { alert("Wait for the current update check to finish."); return }
    channel = choice
    defaults.set(choice.rawValue, forKey: "updateChannel")
    for item in channels.items { item.state = item === sender ? .on : .off }
    available = nil
    refresh()
    manual()
  }

  private func refresh() {
    for p in app.projects { p.layout() }
  }

  func start() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.check(manual: false) }
    timer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { [weak self] _ in
      self?.check(manual: false)
    }
    timer?.tolerance = 300
  }

  @objc private func manual() { check(manual: true) }

  private func check(manual: Bool) {
    guard progress == nil else {
      if manual { alert("An update is already in progress.") }
      return
    }
    showResult = showResult || manual
    if checking { return }
    checking = true
    let selected = channel
    let current = Bundle.main.object(forInfoDictionaryKey: "PECommit") as? String ?? ""
    DispatchQueue.global(qos: .utility).async {
      let result = Result { try PERelease.check(selected, current: current) }
      DispatchQueue.main.async {
        self.checking = false
        let notify = self.showResult
        self.showResult = false
        guard !app.quitting, self.progress == nil else { return }
        switch result {
        case .failure(let error):
          if notify {
            let message = error.localizedDescription
            if selected == .stable && message.contains("404") {
              alert("No stable release of PE is available yet.")
            } else { alert("Could not check for PE updates.\n\n" + message) }
          }
        case .success(let release):
          self.available = release
          self.refresh()
          guard notify else { return }
          guard let release else { alert("PE is up to date on \(selected.rawValue)."); return }
          if alert("PE \(release.label) is available on \(selected.rawValue).",
                   ["Update and Restart", "Later"]) == 0 { self.install() }
        }
      }
    }
  }

  func install() {
    guard let release = available, progress == nil, !app.quitting else { return }
    progress = "Downloading…"
    refresh()
    let launch = Bundle.main.bundleURL
    let current = Bundle.main.object(forInfoDictionaryKey: "PECommit") as? String
    DispatchQueue.global(qos: .utility).async {
      let result = Result {
        let installation = try PEInstallation.resolve(launch: launch, current: current)
        let staged = try release.stage(for: installation.url) { status in
          DispatchQueue.main.async { self.progress = status; self.refresh() }
        }
        return (installation, staged)
      }
      DispatchQueue.main.async {
        switch result {
        case .success(let (installation, url)):
          self.installation = installation
          self.staged = url
          self.progress = "Restarting…"
          self.refresh()
          app.restart()
          self.installation = nil
          if !app.quitting && self.staged != nil {
            try? fm.removeItem(at: url.deletingLastPathComponent())
            self.staged = nil
          }
        case .failure(let error):
          alert("PE could not install the update.\n\n" + error.localizedDescription)
        }
        self.progress = nil
        self.refresh()
      }
    }
  }

  // Called only after all projects saved. A failed swap leaves both bundles intact.
  func restart(at destination: URL, launch: () throws -> Void) throws {
    guard let staged else { return try launch() }
    try PERelease.swap(destination, staged)
    do { try launch() } catch {
      do { try PERelease.swap(destination, staged) } catch {
        self.staged = nil
        throw UpdateError("The previous PE version is saved at " + staged.path)
      }
      throw error
    }
    let old = defaults.url(forKey: "previousPE")
    defaults.set(staged, forKey: "previousPE")
    if let old, old != staged, old.lastPathComponent == "PE.app",
      old.deletingLastPathComponent().deletingLastPathComponent() == destination.deletingLastPathComponent(),
      old.deletingLastPathComponent().lastPathComponent.hasPrefix(".PE-update-") {
      try? fm.trashItem(at: old.deletingLastPathComponent(), resultingItemURL: nil)
    }
  }
}
