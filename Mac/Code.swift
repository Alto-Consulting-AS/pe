import Cocoa

let palette = [ink, C(0x7d8794), C(0x90b77c), C(0x78b5da), C(0xee985a), C(0xe2c17a), C(0xb59bce)]
private let paletteAttrs: [[NSAttributedString.Key: Any]] = palette.map { [.foregroundColor: $0] }
private let diffInkAttrs: [[NSAttributedString.Key: Any]] = diffInk.map { [.foregroundColor: $0] }
private let emptyAttrs: [NSAttributedString.Key: Any] = [:]
@_silgen_name("editor_tokens") private func scanTokens(
  _ input: UnsafePointer<UInt8>, _ length: Int, _ output: UnsafeMutablePointer<UInt32>,
  _ capacity: Int
) -> Int
final class Code: NSTextView, NSTextStorageDelegate {
  // All text rendering runs on the main thread. Each pass copies only typed triples.
  private static var scratch = [UInt32](repeating: 0, count: 8000 * 3)
  private static let lineNumberColor = C(0x747e8a)
  private static let currentLineColor = C(0x292d33)
  private static let diffActiveLineColor = srgbWhite.withAlphaComponent(0.075)
  private static let highlightFillColor = C(0x6387ac).withAlphaComponent(0.45)
  private static let diffCaretColor = C(0xe6e8ec)
  private var loadingText = false
  private var usesCRLF = false
  private var skipColorize = true
  private var lastEditedRange: NSRange?
  private var editNeedsFullColorize = false
  private var sawShouldChange = false
  private var cachedMetricSize: CGFloat = -1
  private var cachedNumberAttrs: [NSAttributedString.Key: Any] = [:]
  private var cachedSelectedNumberAttrs: [NSAttributedString.Key: Any] = [:]
  private var cachedDigitWidth: CGFloat = 0
  private var cachedIndentWidth: CGFloat = 0
  private(set) var paneZoom = PaneZoom(.editor)
  var textSize: CGFloat { paneZoom.size }
  var starts = [0], numbers = DiffNumbers(), markers = Set<Int>(), offset = 0, stack = [NSRange](),
    folds = [NSRange]()
  var highlights = [NSRange](), bands = [UInt8](), isLeft = false, wrap = false
  var preferredColumn: Int?
  var mapping = DiffLines()
  var focusChanged: (() -> Void)?
  var pageMove: ((Int) -> Void)?
  var file = "" {
    didSet {
      if file.isEmpty {
        skipColorize = true
      } else {
        let ext = file.ns.pathExtension.lowercased()
        skipColorize = ext == "txt" || ext == "log"
      }
    }
  }
  var blame: Blame?
  var gutter: CGFloat {
    if inDiff { return 10 }
    var n = offset + starts.count
    var digits = 1
    while n >= 10 {
      n /= 10
      digits += 1
    }
    return blameWidth
      + max(
        offset > 99999 ? 92 : 66,
        CGFloat(digits + 2) * textSize * 0.65 + 16)
  }
  var body: NSString { (textStorage?.mutableString ?? NSMutableString()) }
  var observer: NSObjectProtocol?
  deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }
  static func make(_ edit: Bool, role: PaneZoom.Role = .editor) -> (NSScrollView, Code) {
    let s = NSScrollView()
    s.hasVerticalScroller = true
    s.hasHorizontalScroller = true
    s.autohidesScrollers = true
    s.backgroundColor = base
    s.borderType = .noBorder
    let v = Code(frame: R(x: 0, y: 0, width: 500, height: 420))
    v.isRichText = false
    v.textStorage?.delegate = v
    v.isEditable = edit
    v.allowsUndo = edit
    v.paneZoom = PaneZoom(role)
    v.font = mono(v.textSize)
    v.textColor = ink
    v.backgroundColor = v.inDiff ? diffBase : base
    s.backgroundColor = v.backgroundColor
    if v.inDiff {
      v.isSelectable = true
      s.scrollerStyle = .overlay
      v.defaultParagraphStyle = v.diffParagraphStyle
    }
    v.insertionPointColor = srgbWhite
    v.undoManager?.levelsOfUndo = 100
    v.isAutomaticQuoteSubstitutionEnabled = false
    v.isAutomaticDashSubstitutionEnabled = false
    v.isAutomaticTextReplacementEnabled = false
    v.isAutomaticSpellingCorrectionEnabled = false
    v.isContinuousSpellCheckingEnabled = false
    v.isAutomaticLinkDetectionEnabled = false
    v.isHorizontallyResizable = true
    v.isVerticallyResizable = true
    v.maxSize = NSSize(width: 1e8, height: 1e9)
    v.minSize = NSSize(width: 100, height: 100)
    v.autoresizingMask = [.width]
    v.textContainer?.widthTracksTextView = false
    v.textContainer?.containerSize = NSSize(width: 1e8, height: 1e9)
    v.textContainerInset = NSSize(width: v.gutter, height: 9)
    v.layoutManager?.allowsNonContiguousLayout = true
    v.layoutManager?.backgroundLayoutEnabled = false
    v.usesFindBar = true
    v.isIncrementalSearchingEnabled = true
    s.documentView = v
    s.contentView.postsBoundsChangedNotifications = true
    v.observer = NotificationCenter.default.addObserver(
      forName: NSView.boundsDidChangeNotification, object: s.contentView, queue: .main
    ) { [weak v] _ in
      v?.blame?.dismiss()
      v?.colorize()
    }
    return (s, v)
  }
  func setWrap(_ on: Bool) {
    wrap = on
    isHorizontallyResizable = !on
    textContainer?.widthTracksTextView = on
    if on {
      setFrameSize(
        NSSize(width: enclosingScrollView?.contentSize.width ?? 500, height: frame.height))
    } else {
      textContainer?.containerSize = NSSize(width: 1e8, height: 1e9)
    }
    enclosingScrollView?.hasHorizontalScroller = !on
    needsDisplay = true
  }
  func load(_ text: String, colorizeNow: Bool = true) {
    loadingText = true
    usesCRLF = false
    lastEditedRange = nil
    editNeedsFullColorize = false
    sawShouldChange = false
    let hadFolds = !folds.isEmpty
    folds = []
    stack = []
    highlights = []
    textContainerInset = NSSize(width: gutter, height: 9)
    let face = mono(textSize)
    if inDiff {
      let style = diffParagraphStyle
      defaultParagraphStyle = style
      typingAttributes = [.font: face, .foregroundColor: ink, .paragraphStyle: style]
    } else {
      typingAttributes = [.font: face, .foregroundColor: ink]
    }
    string = text
    if hadFolds, let storage = textStorage, storage.length > 0 {
      storage.setAttributes(typingAttributes, range: NSRange(location: 0, length: storage.length))
    }
    setSelectedRange(NSRange(location: 0, length: 0))
    undoManager?.removeAllActions(withTarget: self)
    starts = [0]
    starts.reserveCapacity(inDiff ? mapping.count + 1 : max(64, text.utf8.count / 40))
    appendBreaks(text, offset: 0, to: &starts)
    lastRange = nil
    loadingText = false
    if colorizeNow { colorize() }
    needsDisplay = true
  }
  private func appendBreaks(_ text: String, offset: Int, to result: inout [Int]) {
    var source = text
    source.withUTF8 { bytes in
      guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
      let count = bytes.count
      var ascii = true
      var p = 0
      let raw = UnsafeRawPointer(base)
      while p + 8 <= count {
        if (raw.loadUnaligned(fromByteOffset: p, as: UInt64.self) & 0x8080_8080_8080_8080) != 0 {
          ascii = false
          break
        }
        p += 8
      }
      if ascii {
        while p < count {
          if base[p] >= 128 {
            ascii = false
            break
          }
          p += 1
        }
      }
      if ascii {
        var pos = 0
        while pos < count, let hit = memchr(base + pos, 10, count - pos) {
          let nl = raw.distance(to: hit)
          if nl > 0 && base[nl - 1] == 13 { usesCRLF = true }
          result.append(offset + nl + 1)
          pos = nl + 1
        }
        return
      }
      var i = offset
      var prev: UInt8 = 0
      for byte in bytes {
        if byte < 128 || byte >= 192 { i += 1 }
        if byte >= 240 { i += 1 }
        if byte == 10 {
          if prev == 13 { usesCRLF = true }
          result.append(i)
        }
        prev = byte
      }
    }
  }
  override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
    let ok = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    if ok && !loadingText {
      sawShouldChange = true
      if !folds.isEmpty || lastRange == nil || affectedCharRange.length > 512 {
        editNeedsFullColorize = true
      } else {
        if affectedCharRange.length > 0 && NSMaxRange(affectedCharRange) <= body.length {
          let len = affectedCharRange.length
          withUnsafeTemporaryAllocation(of: unichar.self, capacity: len) { buf in
            body.getCharacters(buf.baseAddress!, range: affectedCharRange)
            for idx in 0..<len where buf[idx] == 47 || buf[idx] == 42 {
              editNeedsFullColorize = true
              break
            }
          }
        }
        if !editNeedsFullColorize, let rep = replacementString {
          if rep.utf16.count > 512 {
            editNeedsFullColorize = true
          } else {
            var copy = rep
            copy.withUTF8 { bytes in
              for b in bytes where b == 47 || b == 42 {
                editNeedsFullColorize = true
                break
              }
            }
          }
        }
      }
    }
    return ok
  }
  func textStorage(
    _ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
    range edited: NSRange, changeInLength delta: Int
  ) {
    guard !loadingText, mask.contains(.editedCharacters) else { return }
    let first = line(edited.location) + 1
    let after = line(NSMaxRange(edited) - delta) + 1
    var inserted = [Int]()
    if edited.length > 0 {
      appendBreaks(
        storage.mutableString.substring(with: edited), offset: edited.location, to: &inserted)
    }
    if delta != 0 { for j in after..<starts.count { starts[j] += delta } }
    if first != after || !inserted.isEmpty { starts.replaceSubrange(first..<after, with: inserted) }
    if var old = lastRange {
      if edited.location >= old.location && edited.location <= NSMaxRange(old) {
        old.length = max(0, min(storage.length - old.location, old.length + delta))
        lastRange = old
      } else {
        editNeedsFullColorize = true
      }
    }
    if let prev = lastEditedRange {
      lastEditedRange = NSUnionRange(prev, edited)
    } else {
      lastEditedRange = edited
    }
  }
  func line(_ pos: Int) -> Int {
    var lo = 0
    var hi = starts.count
    while lo + 1 < hi {
      let m = (lo + hi) / 2
      if starts[m] <= pos { lo = m } else { hi = m }
    }
    return lo
  }
  func range(_ i: Int) -> NSRange {
    let j = min(max(0, i), starts.count - 1)
    return NSRange(
      location: starts[j], length: (j + 1 < starts.count ? starts[j + 1] : body.length) - starts[j])
  }
  func jump(_ n: Int, _ col: Int = 0, _ length: Int = 0) {
    let r = range(n)
    let p = min(NSMaxRange(r), r.location + col)
    let sel = NSRange(location: p, length: min(length, body.length - p))
    setSelectedRange(sel)
    scrollRangeToVisible(sel)
    colorize()
  }
  var lastRange: NSRange?
  func colorize() {
    guard !loadingText, !skipColorize, let lm = layoutManager, let tc = textContainer,
      body.length > 0, visibleRect.height > 0
    else { return }
    let g = lm.glyphRange(forBoundingRect: visibleRect, in: tc)
    let r = lm.characterRange(forGlyphRange: g, actualGlyphRange: nil)
    if let old = lastRange, NSLocationInRange(r.location, old), NSMaxRange(r) <= NSMaxRange(old) {
      return
    }
    let start = max(0, r.location - 3000)
    let end = min(body.length, start + 48000, NSMaxRange(r) + 6000)
    guard end > start else { return }
    let region = NSRange(location: start, length: end - start)
    // Clear styling outside the moving window so long scrolls do not accumulate tokens.
    if let previous = lastRange, previous.location < body.length {
      lm.setTemporaryAttributes(
        emptyAttrs,
        forCharacterRange: NSIntersectionRange(previous, NSRange(location: 0, length: body.length)))
    }
    lastRange = region
    applyTokens(in: region, layoutManager: lm)
  }
  private func applyTokens(in region: NSRange, layoutManager lm: NSLayoutManager) {
    var t = body.substring(with: region)
    let count = t.withUTF8 { bytes in
      Self.scratch.withUnsafeMutableBufferPointer { dest in
        scanTokens(bytes.baseAddress!, bytes.count, dest.baseAddress!, dest.count)
      }
    }
    let attrs = inDiff ? diffInkAttrs : paletteAttrs
    let length = body.length
    let start = region.location
    for i in stride(from: 0, to: count, by: 3) {
      let span = NSRange(location: start + Int(Self.scratch[i]), length: Int(Self.scratch[i + 1]))
      if NSMaxRange(span) <= length {
        lm.setTemporaryAttributes(attrs[Int(Self.scratch[i + 2])], forCharacterRange: span)
      }
    }
  }
  private func colorizeLines(_ edited: NSRange) -> Bool {
    guard !loadingText, !skipColorize, let lm = layoutManager, body.length > 0 else { return true }
    let bodyLen = body.length
    let loc = min(edited.location, bodyLen)
    let endLoc = min(NSMaxRange(edited), bodyLen)
    let firstLine = line(loc)
    let lastLine = endLoc < bodyLen ? line(endLoc) : (starts.count - 1)
    let start = starts[firstLine]
    let end = lastLine + 1 < starts.count ? starts[lastLine + 1] : bodyLen
    let len = end - start
    guard len >= 0, len <= 8192 else { return false }
    if start > 0,
      let prevColor = lm.temporaryAttribute(
        .foregroundColor, atCharacterIndex: start - 1, effectiveRange: nil) as? C,
      prevColor == (inDiff ? diffInk[1] : palette[1])
    {
      return false
    }
    let region = NSRange(location: start, length: len)
    if len > 0 {
      var hasBlockChar = false
      withUnsafeTemporaryAllocation(of: unichar.self, capacity: len) { buf in
        body.getCharacters(buf.baseAddress!, range: region)
        for idx in 0..<len where buf[idx] == 47 || buf[idx] == 42 {
          hasBlockChar = true
          break
        }
      }
      if hasBlockChar { return false }
    }
    lm.setTemporaryAttributes(emptyAttrs, forCharacterRange: region)
    if len > 0 { applyTokens(in: region, layoutManager: lm) }
    return true
  }
  override func didChangeText() {
    let hadFolds = !folds.isEmpty
    if hadFolds { font = mono(textSize) }
    let edited = lastEditedRange
    let needFull =
      !sawShouldChange || editNeedsFullColorize || hadFolds || lastRange == nil || edited == nil
    lastEditedRange = nil
    editNeedsFullColorize = false
    sawShouldChange = false
    stack = []
    folds = []
    highlights = []
    super.didChangeText()
    if !needFull, let edited, colorizeLines(edited) {
      needsDisplay = true
      return
    }
    if let old = lastRange, old.location < body.length {
      layoutManager?.setTemporaryAttributes(
        emptyAttrs,
        forCharacterRange: NSIntersectionRange(old, NSRange(location: 0, length: body.length)))
    }
    lastRange = nil
    colorize()
    needsDisplay = true
  }
  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok {
      needsDisplay = true
      focusChanged?()
    }
    return ok
  }
  override func resignFirstResponder() -> Bool {
    let ok = super.resignFirstResponder()
    if ok { needsDisplay = true }
    return ok
  }
  override func draw(_ rect: R) {
    super.draw(rect)
    if inDiff, window?.firstResponder === self, numbers.indices.contains(caretLine),
      let caret = caretRect, rect.intersects(caret)
    {
      Self.diffCaretColor.setFill()
      caret.insetBy(dx: 0, dy: 1).fill()
    }
  }
  private func ensureDrawMetrics() {
    guard cachedMetricSize != textSize else { return }
    cachedMetricSize = textSize
    let numberFont = mono(max(8, textSize - 2))
    cachedNumberAttrs = [.font: numberFont, .foregroundColor: Self.lineNumberColor]
    cachedSelectedNumberAttrs = [.font: numberFont, .foregroundColor: ink]
    cachedDigitWidth = ("0" as NSString).size(withAttributes: cachedNumberAttrs).width
    cachedIndentWidth = (" " as NSString).size(withAttributes: [.font: mono(textSize)]).width
  }
  override func drawBackground(in rect: R) {
    super.drawBackground(in: rect)
    guard let lm = layoutManager, let tc = textContainer, body.length > 0 else { return }
    ensureDrawMetrics()
    let origin = textContainerOrigin
    let glyphs = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: 0, dy: -origin.y), in: tc)
    let visible = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    let first = line(visible.location)
    let gx = visibleRect.minX
    let gutterWidth = gutter
    let indentWidth = isEditable ? cachedIndentWidth : 0
    let digitWidth = cachedDigitWidth
    let numberAttrs = cachedNumberAttrs
    let selectedNumberAttrs = cachedSelectedNumberAttrs
    let selected = line(selectedRange().location)
    let body = self.body
    let bodyLength = body.length
    var i = first
    while i < starts.count && starts[i] < bodyLength {
      let g = lm.glyphIndexForCharacter(at: starts[i])
      let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
      let y = frag.minY + origin.y
      if y > rect.maxY { break }
      if bands.indices.contains(i), bands[i] > 0 {
        let k = Int(bands[i])
        let color = diffColors[k]
        if !(k == 1 && isLeft || k == 2 && !isLeft) {
          color.setFill()
          R(x: 0, y: y, width: bounds.width, height: frag.height).fill()
        }
      } else if i == selected && isEditable {
        Self.currentLineColor.setFill()
        R(x: 0, y: y, width: bounds.width, height: frag.height).fill()
      }
      if inDiff {
        if i == selected && window?.firstResponder === self {
          Self.diffActiveLineColor.setFill()
          R(x: 0, y: y, width: bounds.width, height: frag.height).fill()
        }
        i += 1
        continue
      }
      let l = numbers.indices.contains(i) ? numbers[i] : offset + i + 1
      base.setFill()
      R(x: gx, y: y, width: gutterWidth, height: frag.height).fill()
      if let blame { drawBlame(blame, line: i, first: first, x: gx, y: y, height: frag.height) }
      if l != 0 {
        let str = "\(l)"
        let attrs = i == selected ? selectedNumberAttrs : numberAttrs
        str.draw(
          at: NSPoint(x: gx + gutterWidth - 14 - CGFloat(str.count) * digitWidth, y: y + 1),
          withAttributes: attrs)
      }
      if markers.contains(i + 1) {
        accent.setFill()
        R(x: gx + gutterWidth - 5, y: y, width: 3, height: frag.height).fill()
      }
      if isEditable {
        let lineStart = starts[i]
        let count = min(120, bodyLength - lineStart)
        if count >= 4 {
          var spaces = 0
          withUnsafeTemporaryAllocation(of: unichar.self, capacity: count) { buf in
            body.getCharacters(buf.baseAddress!, range: NSRange(location: lineStart, length: count))
            while spaces < count && buf[spaces] == 32 { spaces += 1 }
          }
          if spaces >= 4 {
            edge.setFill()
            for depth in stride(from: 4, through: spaces, by: 4) {
              R(
                x: origin.x + 5 + CGFloat(depth) * indentWidth, y: y,
                width: 0.5,
                height: frag.height
              ).fill()
            }
          }
        }
      }
      i += 1
    }
    for h in highlights
    where NSMaxRange(h) <= bodyLength && NSIntersectionRange(h, visible).length > 0 {
      let gr = lm.glyphRange(forCharacterRange: h, actualCharacterRange: nil)
      if NSIntersectionRange(gr, glyphs).length > 0 {
        Self.highlightFillColor.setFill()
        lm.boundingRect(forGlyphRange: gr, in: tc).offsetBy(dx: origin.x, dy: origin.y).fill()
      }
    }
  }
  override func scrollWheel(with event: NSEvent) {
    if let move = pageMove, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
      let d = event.scrollingDeltaY
      if d > 0 && visibleRect.minY <= 1 {
        move(-35)
        return
      }
      if d < 0 && visibleRect.maxY >= bounds.maxY - 2 {
        move(max(1, starts.count - 36))
        return
      }
    }
    super.scrollWheel(with: event)
  }
  private static let pairs: [String: String] = [
    "(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'",
  ]
  override func insertText(_ string: Any, replacementRange: NSRange) {
    if isEditable, let t = string as? String, t.count == 1,
      replacementRange.location == NSNotFound || replacementRange == selectedRange()
    {
      let r = selectedRange()
      if r.length == 0 && r.location < body.length && Self.pairs.values.contains(t)
        && body.substring(with: NSRange(location: r.location, length: 1)) == t
      {
        setSelectedRange(NSRange(location: r.location + 1, length: 0))
        return
      }
      if let end = Self.pairs[t],
        t != "'" || r.length > 0 || r.location == 0 || body.character(at: r.location - 1) == 32
      {
        super.insertText(t + body.substring(with: r) + end, replacementRange: r)
        setSelectedRange(NSRange(location: r.location + 1, length: r.length))
        return
      }
    }
    super.insertText(string, replacementRange: replacementRange)
  }
  override func insertNewline(_ sender: Any?) {
    let r = selectedRange()
    let l = starts[line(r.location)]
    let prefix = body.substring(with: NSRange(location: l, length: r.location - l))
    let indent = String(prefix.prefix { $0 == " " || $0 == "\t" })
    let extra = prefix.last.map { "{[:(".contains($0) } ?? false
    insertText(
      (usesCRLF ? "\r\n" : "\n") + indent + (extra ? "    " : ""), replacementRange: r)
  }
  func enclosing(_ pos: Int, _ end: Int) -> NSRange? {
    let text = body
    let length = text.length
    let start = min(pos, length)
    guard start > 0, end < length, end - start < 200_000 else { return nil }
    // Scan UTF-16 in small blocks. The buffer stays bounded even on a long
    // line, and we don't cross the NSTextStorage bridge for every character.
    return withUnsafeTemporaryAllocation(of: unichar.self, capacity: 2048) { buffer in
      var backwardDepth = [0, 0, 0]
      // Resume after the last match of each type. Unmatched opening
      // brackets must never cause a rescan of the entire remaining file.
      var forward = [start, start, start]
      var edge = start
      let lower = max(0, start - 100_000)
      while edge > lower {
        let base = max(lower, edge - 1024)
        text.getCharacters(buffer.baseAddress!, range: NSRange(location: base, length: edge - base))
        for index in stride(from: edge - base - 1, through: 0, by: -1) {
          let open = buffer[index]
          let kind: Int
          switch open {
          case 40, 41: kind = 0
          case 91, 93: kind = 1
          case 123, 125: kind = 2
          default: continue
          }
          if open == 41 || open == 93 || open == 125 {
            backwardDepth[kind] += 1
            continue
          }
          if backwardDepth[kind] > 0 {
            backwardDepth[kind] -= 1
            continue
          }
          let left = base + index
          let close = open + (open == 40 ? 1 : 2)
          let limit = min(length, left + 200_000)
          var cursor = forward[kind]
          var depth = 1
          while cursor < limit && depth > 0 {
            let count = min(1024, limit - cursor)
            text.getCharacters(
              buffer.baseAddress! + 1024, range: NSRange(location: cursor, length: count))
            for offset in 0..<count {
              let unit = buffer[1024 + offset]
              cursor += 1
              if unit == open { depth += 1 }
              if unit == close {
                depth -= 1
                if depth == 0 { break }
              }
            }
          }
          forward[kind] = cursor
          if depth == 0 && cursor > end {
            return NSRange(location: left, length: cursor - left)
          }
        }
        edge = base
      }
      return nil
    }
  }
  func expand(_ shrink: Bool) {
    if shrink {
      if let r = stack.popLast() { setSelectedRange(r) }
      return
    }
    let r = selectedRange()
    var candidates = [
      selectionRange(forProposedRange: r, granularity: .selectByWord), body.lineRange(for: r),
      NSRange(location: 0, length: body.length),
    ]
    if let b = enclosing(r.location, NSMaxRange(r)) {
      candidates += [NSRange(location: b.location + 1, length: b.length - 2), b]
    }
    if let bigger = candidates.filter({
      $0.length > r.length && $0.location <= r.location && NSMaxRange($0) >= NSMaxRange(r)
    }).min(by: { $0.length < $1.length }) {
      stack.append(r)
      setSelectedRange(bigger)
      scrollRangeToVisible(bigger)
    }
  }
  func occurrences() {
    var next = [NSRange]()
    let r = selectedRange()
    if r.length > 0 && r.length < 128 && NSMaxRange(r) <= body.length {
      let t = body.substring(with: r)
      var pos = max(0, r.location - 10000)
      let end = min(body.length, r.location + 10000)
      while pos < end && next.count < 300 {
        let x = body.range(
          of: t, options: .literal, range: NSRange(location: pos, length: end - pos))
        if x.location == NSNotFound { break }
        next.append(x)
        pos = NSMaxRange(x)
      }
    } else if let b = enclosing(r.location, r.location) {
      next = [
        NSRange(location: b.location, length: 1), NSRange(location: NSMaxRange(b) - 1, length: 1),
      ]
    }
    if next != highlights {
      highlights = next
      needsDisplay = true
    }
  }
  func duplicate() {
    let r = selectedRange()
    let t = r.length == 0 ? body.lineRange(for: r) : r
    let value = body.substring(with: t)
    let extra = r.length == 0 && !value.hasSuffix("\n") ? "\n" : ""
    insertText(extra + value, replacementRange: NSRange(location: NSMaxRange(t), length: 0))
  }
  func comment() {
    let r = body.lineRange(for: selectedRange())
    let prefix =
      ["py", "sh", "toml", "yaml", "yml"].contains(file.url.pathExtension) ? "# " : "// "
    var lines = body.substring(with: r).components(separatedBy: "\n")
    let remove = lines.first?.hasPrefix(prefix) == true
    for i in lines.indices where !lines[i].isEmpty {
      if remove {
        if lines[i].hasPrefix(prefix) { lines[i].removeFirst(prefix.count) }
      } else {
        lines[i] = prefix + lines[i]
      }
    }
    let t = lines.joined(separator: "\n")
    insertText(t, replacementRange: r)
    setSelectedRange(NSRange(location: r.location, length: t.ns.length))
  }
}
extension Code {
  func updateZoom(_ delta: Int) {
    paneZoom.adjust(delta)
    let r = selectedRange()
    let anchor = characterIndexForInsertion(
      at: NSPoint(x: visibleRect.minX + gutter + 7, y: visibleRect.minY + 10))
    font = mono(textSize)
    textStorage?.addAttribute(
      .font, value: mono(textSize), range: NSRange(location: 0, length: body.length))
    textContainerInset = NSSize(width: gutter, height: 9)
    if inDiff {
      defaultParagraphStyle = diffParagraphStyle
      spaceDiffLines()
    }
    for f in folds where NSMaxRange(f) <= body.length {
      textStorage?.addAttribute(.font, value: mono(0.01), range: f)
    }
    if anchor <= body.length { scrollRangeToVisible(NSRange(location: anchor, length: 0)) }
    setSelectedRange(r)
    lastRange = nil
    colorize()
    needsDisplay = true
  }
  func toggleFold() {
    guard isEditable, let lm = layoutManager else { return }
    if !folds.isEmpty {
      for r in folds {
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: r)
        textStorage?.addAttribute(.font, value: mono(textSize), range: r)
      }
      folds = []
      lastRange = nil
      colorize()
      return
    }
    let p = selectedRange().location
    guard let b = enclosing(p, p), line(b.location) + 1 < line(NSMaxRange(b) - 1) else { return }
    let start = starts[line(b.location) + 1]
    let end = starts[line(NSMaxRange(b) - 1)]
    let r = NSRange(location: start, length: end - start)
    folds = [r]
    textStorage?.addAttribute(.font, value: mono(0.01), range: r)
    lm.setTemporaryAttributes([.foregroundColor: srgbClear], forCharacterRange: r)
    setSelectedRange(NSRange(location: b.location, length: 0))
    needsDisplay = true
  }
}
