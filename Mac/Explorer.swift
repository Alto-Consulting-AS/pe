import Cocoa

// The project list is flat. Its depth field describes the currently visible outline.
extension Project {
  func focusTree() {
    if !showTree || showChanges {
      showChanges = false
      showTree = true
      changesPanel?.list.items = []
      layout()
      scheduleReclaim()
    }
    let target = tree.items.firstIndex(where: { $0.str(0) == path }) ?? max(0, tree.index)
    win.makeFirstResponder(tree.table)
    tree.pick(target)
  }

  func navigateTree(_ key: String) -> Bool {
    guard ["up", "down", "left", "right", "enter", "home", "end"].contains(key) else {
      return false
    }
    let rows = tree.items
    guard !rows.isEmpty else { return true }
    let i = tree.index
    if key == "home" || key == "end" || !rows.indices.contains(i) {
      tree.pick(key == "end" || (i < 0 && key == "up") ? rows.count - 1 : 0)
      return true
    }
    let row = rows[i]
    let folder = row[1] as? Bool == true
    let depth = row.num(2)
    let isOpen = folder && expanded.contains(row.str(0))
    switch key {
    case "up": tree.pick(i - 1)
    case "down": tree.pick(i + 1)
    case "right":
      if folder && !isOpen {
        openTree(i)
      } else if isOpen && i + 1 < rows.count && rows[i + 1].num(2) > depth {
        tree.pick(i + 1)
      }
    case "left":
      if isOpen {
        openTree(i)
      } else if depth > 0, let parent = rows[..<i].lastIndex(where: { $0.num(2) < depth }) {
        tree.pick(parent)
      }
    case "enter": openTree(i)
    default: break
    }
    return true
  }
}

struct ExplorerIcon {
  let symbol: String
  let color: C
  init(_ symbol: String, _ color: Int) {
    self.symbol = symbol
    self.color = C(color)
  }

  static func style(_ filename: String, folder: Bool, expanded: Bool) -> ExplorerIcon {
    let name = filename.lowercased()
    if folder {
      let tint: Int
      switch name {
      case "src", "source", "sources", "lib", "crates": tint = 0x5fdbbd
      case "test", "tests", "spec", "__tests__": tint = 0x98d477
      case "docs", "documentation", "examples": tint = 0xefbb6c
      case "assets", "images", "resources", "public": tint = 0xe994c6
      case "scripts", "bin", "tools": tint = 0x75d4ed
      case "config", "settings", "deploy", "infra": tint = 0xc7a0fb
      default: tint = name.hasPrefix(".") ? 0xae99d7 : expanded ? 0x9ccaff : 0x75a9e9
      }
      return ExplorerIcon(expanded ? "folder.fill" : "folder", tint)
    }
    if name.hasPrefix("dockerfile") || name.hasPrefix("docker-compose") {
      return ExplorerIcon("shippingbox.fill", 0x5bbcff)
    }
    if name.hasPrefix(".git") { return ExplorerIcon("arrow.triangle.branch", 0xf08b70) }
    if name.hasPrefix(".env") { return ExplorerIcon("slider.horizontal.3", 0xe9b668) }
    if name == "pom.xml" { return ExplorerIcon("m.square.fill", 0xf48d76) }
    switch (name as NSString).pathExtension {
    case "rs": return ExplorerIcon("r.square.fill", 0xf09a72)
    case "swift": return ExplorerIcon("swift", 0xff9964)
    case "java": return ExplorerIcon("cup.and.saucer.fill", 0xed846c)
    case "kt", "kts": return ExplorerIcon("k.square.fill", 0xc396ff)
    case "ts", "tsx": return ExplorerIcon("t.square.fill", 0x68b5ff)
    case "js", "jsx", "mjs": return ExplorerIcon("j.square.fill", 0xf4d66a)
    case "py": return ExplorerIcon("p.square.fill", 0xffcf63)
    case "go": return ExplorerIcon("g.square.fill", 0x67d9ea)
    case "md", "mdx", "markdown": return ExplorerIcon("text.alignleft", 0x71afff)
    case "json", "jsonl", "jsonc": return ExplorerIcon("curlybraces", 0xd4a0ff)
    case "yaml", "yml", "toml", "ini", "properties":
      return ExplorerIcon("slider.horizontal.3", 0xf6be68)
    case "sh", "bash", "zsh", "fish", "command": return ExplorerIcon("terminal.fill", 0x6cd9ae)
    case "xml", "html", "svg":
      return ExplorerIcon("chevron.left.forwardslash.chevron.right", 0xff9674)
    case "css", "scss", "sass": return ExplorerIcon("number", 0x81beff)
    case "sql", "db": return ExplorerIcon("cylinder.fill", 0x64d2cc)
    case "png", "jpg", "jpeg", "webp", "icns": return ExplorerIcon("photo", 0xf49acc)
    case "lock": return ExplorerIcon("lock.fill", 0xd5b27e)
    case "log", "txt": return ExplorerIcon("doc.text", 0xacc6d9)
    default: return ExplorerIcon("doc", 0x9eaec3)
    }
  }
}
