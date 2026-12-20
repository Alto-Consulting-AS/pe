import Cocoa

let diffBase = C(0x2b2b2b)
let diffColors = [diffBase, C(0x294436), C(0x503438), C(0x303e4a), C(0x383b40)]
let diffInk = [
  C(0xa9b7c6), C(0x888888), C(0x7a9e60), C(0x6897bb), C(0xf18a29), C(0xffc66d), C(0xb28aba),
]

// Rows are shared by the Rust diff and F7 navigation. Each document contains
// only its own lines, so selecting text never copies padding from the other side.
struct DiffLines {
  // A side with no missing lines already maps one-to-one. Avoid two full
  // index arrays for unchanged files and for the longer side of pure inserts.
  let count: Int
  // Each side is limited to 8 MiB, so even all-newline inputs fit in UInt32.
  private var rows = [UInt32]()
  private var offsets = [UInt32]()
  init(_ kinds: [UInt8] = [], left: Bool = false) {
    let gap: UInt8 = left ? 1 : 2
    guard kinds.contains(gap) else {
      count = kinds.count
      return
    }
    offsets.reserveCapacity(kinds.count + 1)
    for (row, kind) in kinds.enumerated() {
      offsets.append(UInt32(rows.count))
      if kind != gap { rows.append(UInt32(row)) }
    }
    offsets.append(UInt32(rows.count))
    count = rows.count
  }
  func row(_ line: Int) -> Int {
    if offsets.isEmpty { return (0..<count).contains(line) ? line : count }
    return rows.indices.contains(line) ? Int(rows[line]) : offsets.count - 1
  }
  func line(_ row: Int) -> Int {
    if offsets.isEmpty { return min(max(0, row), count) }
    return Int(offsets[min(max(0, row), offsets.count - 1)])
  }
}

// A normal pane is numbered consecutively, including across insertions on
// the opposite side. Only collapsed context needs explicit line numbers.
struct DiffNumbers {
  private var first = 0
  private var explicit = [Int]()
  private(set) var count = 0
  var indices: Range<Int> { 0..<count }
  subscript(_ i: Int) -> Int { explicit.isEmpty ? first + i : explicit[i] }

  mutating func append(start: Int, count length: Int, capacity: Int) {
    if count == 0 { first = start }
    if !explicit.isEmpty || start != first + count {
      if explicit.isEmpty {
        explicit.reserveCapacity(capacity)
        explicit.append(contentsOf: first..<(first + count))
      }
      explicit.append(contentsOf: start..<(start + length))
    }
    count += length
  }
}

private var diffParagraphStyleCache = [CGFloat: NSParagraphStyle]()

extension Code {
  var inDiff: Bool { paneZoom.role == .diff }
  var caretLine: Int { line(selectedRange().location) }
  var diffHeight: CGFloat { ceil(textSize * 1.55) }
  var diffParagraphStyle: NSParagraphStyle {
    let h = diffHeight
    if let cached = diffParagraphStyleCache[h] { return cached }
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = h
    style.maximumLineHeight = h
    diffParagraphStyleCache[h] = style
    return style
  }
  func spaceDiffLines() {
    textStorage?.addAttribute(
      .paragraphStyle, value: diffParagraphStyle, range: NSRange(location: 0, length: body.length))
  }
  func moveDiffLine(_ delta: Int) {
    let target = min(numbers.count - 1, max(0, caretLine + delta))
    guard target >= 0, target != caretLine else { return }
    let desired = preferredColumn ?? selectedRange().location - starts[caretLine]
    let r = range(target)
    var pos = min(r.location + desired, max(r.location, NSMaxRange(r) - 1))
    if pos < body.length { pos = body.rangeOfComposedCharacterSequence(at: pos).location }
    setSelectedRange(NSRange(location: pos, length: 0))
    preferredColumn = desired
  }
  var diffTop: CGFloat { textContainerOrigin.y - visibleRect.minY }
  func loadComparison(_ data: Row, _ runs: Rows, _ kinds: [UInt8], colorizeNow: Bool = true) {
    let side = isLeft ? 2 : 3
    mapping = DiffLines(kinds, left: isLeft)
    numbers = DiffNumbers()
    bands = []
    bands.reserveCapacity(mapping.count)
    for run in runs where run.num(0) != (isLeft ? 1 : 2) {
      let start = run.num(side)
      let count = run.num(1)
      numbers.append(start: start, count: count, capacity: mapping.count)
      bands.append(contentsOf: repeatElement(UInt8(run.num(0)), count: count))
    }
    load(data.str(0), colorizeNow: colorizeNow)
    highlights = data.rows(1).map { mark in
      NSRange(location: starts[mark.num(0)] + mark.num(1), length: mark.num(2))
    }
  }
  var caretRect: NSRect? {
    let selection = selectedRange()
    guard selection.length == 0, selection.location <= body.length, let lm = layoutManager else {
      return nil
    }
    let origin = textContainerOrigin
    if selection.location == body.length {
      let extra = lm.extraLineFragmentRect
      return R(
        x: origin.x + (textContainer?.lineFragmentPadding ?? 5), y: extra.minY + origin.y, width: 2,
        height: diffHeight)
    }
    let g = lm.glyphIndexForCharacter(at: selection.location)
    let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
    return R(
      x: floor(origin.x + frag.minX + lm.location(forGlyphAt: g).x), y: origin.y + frag.minY,
      width: 2, height: frag.height)
  }
}

final class Connectors: NSView {
  private static let numberColor = C(0x818587)
  private static let dividerColor = srgbWhite.withAlphaComponent(0.07)
  private var cachedTextSize: CGFloat = -1
  private var normalAttrs: [NSAttributedString.Key: Any] = [:]
  private var currentAttrs: [NSAttributedString.Key: Any] = [:]
  private var digitWidth: CGFloat = 0
  private var digitHeight: CGFloat = 0
  weak var left: Code?
  weak var right: Code?
  var runs = [(start: Int, end: Int, kind: Int)]()
  override var isFlipped: Bool { true }
  override var isOpaque: Bool { true }
  func configure(_ kinds: [UInt8]) {
    runs.removeAll(keepingCapacity: true)
    for (i, k) in kinds.enumerated() where (1...3).contains(k) {
      if let last = runs.last, last.kind == Int(k) && last.end == i {
        runs[runs.count - 1].end += 1
      } else {
        runs.append((i, i + 1, Int(k)))
      }
    }
    needsDisplay = true
  }
  func configure(runs source: Rows) {
    runs.removeAll(keepingCapacity: true)
    var row = 0
    for entry in source {
      let k = entry.num(0)
      let count = entry.num(1)
      if (1...3).contains(k), count > 0 {
        if let last = runs.last, last.kind == k && last.end == row {
          runs[runs.count - 1].end += count
        } else {
          runs.append((row, row + count, k))
        }
      }
      row += count
    }
    needsDisplay = true
  }
  private func ensureMetrics(_ textSize: CGFloat) {
    guard cachedTextSize != textSize else { return }
    cachedTextSize = textSize
    let font = mono(max(8, textSize - 2))
    normalAttrs = [.font: font, .foregroundColor: Self.numberColor]
    currentAttrs = [.font: font, .foregroundColor: srgbWhite]
    let sz = ("0" as NSString).size(withAttributes: normalAttrs)
    digitWidth = sz.width
    digitHeight = sz.height
  }
  override func draw(_ dirty: R) {
    guard let l = left, let r = right else { return }
    let w = bounds.width
    let h = l.diffHeight
    diffBase.setFill()
    bounds.fill()
    let lt = l.diffTop
    let rt = r.diffTop
    func y(_ v: Code, _ top: CGFloat, _ row: Int) -> CGFloat {
      top + CGFloat(v.mapping.line(row)) * h
    }
    var low = 0
    var high = runs.count
    while low < high {
      let mid = (low + high) / 2
      let end = runs[mid].end
      if max(y(l, lt, end), y(r, rt, end)) < 0 { low = mid + 1 } else { high = mid }
    }
    for run in runs.dropFirst(low) {
      let a = y(l, lt, run.start)
      let b = y(r, rt, run.start)
      if min(a, b) > bounds.height { break }
      let c = y(l, lt, run.end)
      let d = y(r, rt, run.end)
      let p = NSBezierPath()
      p.move(to: .init(x: 0, y: a))
      p.curve(
        to: .init(x: w, y: b), controlPoint1: .init(x: w * 0.58, y: a),
        controlPoint2: .init(x: w * 0.42, y: b))
      p.line(to: .init(x: w, y: d))
      p.curve(
        to: .init(x: 0, y: c), controlPoint1: .init(x: w * 0.42, y: d),
        controlPoint2: .init(x: w * 0.58, y: c))
      p.close()
      diffColors[run.kind].setFill()
      p.fill()
    }
    ensureMetrics(l.textSize)
    let yOff = (h - digitHeight) / 2
    for (v, top, x) in [(l, lt, w / 2 - 10), (r, rt, w - 10)] {
      let start = max(0, Int(-top / h))
      let end = min(v.numbers.count, start + Int(bounds.height / h) + 2)
      guard start < end else { continue }
      let activeLine = v === window?.firstResponder ? v.caretLine : -1
      for i in start..<end where v.numbers[i] > 0 {
        let n = String(v.numbers[i])
        let attrs = i == activeLine ? currentAttrs : normalAttrs
        n.draw(
          at: .init(x: x - CGFloat(n.count) * digitWidth, y: top + CGFloat(i) * h + yOff),
          withAttributes: attrs)
      }
    }
    Self.dividerColor.setFill()
    for x in [CGFloat(0), w - 1] { R(x: x, y: 0, width: 1, height: bounds.height).fill() }
  }
}
