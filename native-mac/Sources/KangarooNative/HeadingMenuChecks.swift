import AppKit
import KangarooCore

extension NativeApp {
  private func checkHeadingLayout(session: Session) throws {
    let original = session.document
    defer { session.document = original; render() }
    let headings: [JSONValue] = (1...6).map { level in
      .object(["type": .string("heading"), "attrs": .object(["level": .number(Decimal(level))]),
        "content": .array([.text("Title 标题 \(level)")])])
    }
    let mixed = [.paragraph("正文")] + headings.flatMap { [$0, .paragraph("正文")] }
    let cases: [([JSONValue], [CGFloat])] = [
      (headings, [0, 68.515625, 123.421875, 167.8125, 203.078125, 232, 251.2890625]),
      (mixed, [0, 57.59375, 115.1875, 164.5, 209.125, 253.8359375, 291.265625, 330.4609375,
        359.2578125, 395.3203125, 419.21875, 452.3359375, 471.625]),
    ]
    for (nodes, offsets) in cases {
      session.document = .object(["type": .string("doc"), "content": .array(nodes)])
      render()
      window.contentView?.layoutSubtreeIfNeeded()
      guard textViews.count == offsets.count, let first = textViews.first, let root = window.contentView else {
        throw BundleFailure("Heading layout did not include the editable final paragraph")
      }
      let top = first.convert(first.bounds, to: root).maxY
      for (index, text) in textViews.enumerated() {
        let offset = top - text.convert(text.bounds, to: root).maxY
        if abs(offset - offsets[index]) > 0.51 {
          throw BundleFailure("Heading layout block \(index) starts at \(offset), expected \(offsets[index])")
        }
        guard let style = text.headingStyle else { continue }
        let range = NSRange(location: 0, length: 0)
        let caret = window.convertFromScreen(text.firstRect(forCharacterRange: range, actualRange: nil))
        let indent = text.convert(caret, from: nil).minX
        if abs(indent - 16) > 0.51 || text.baseFont.fontName != "Menlo-Bold" ||
          text.baseFont.pointSize != style.size {
          throw BundleFailure("H\(style.level) font or initial caret position differs from v3")
        }
      }
    }
  }
  private func checkHeadingWrapping(session: Session) throws {
    let mixed = String(repeating: "Wide 中文 Test 0123 ", count: 14)
    let emoji = String(repeating: "A中B文🙂短项 ", count: 17)
    func heading(_ level: Int, _ string: String) -> JSONValue {
      .object(["type": .string("heading"), "attrs": .object(["level": .number(Decimal(level))]),
        "content": .array([.text(string)])])
    }
    let samples = (1...6).map { heading($0, "A中B文🙂短项 ") }
    session.document = .object(["type": .string("doc"), "content": .array([
      heading(2, mixed), heading(6, emoji), .paragraph(mixed),
    ] + samples)])
    render()
    window.contentView?.layoutSubtreeIfNeeded()
    // UTF-16 line lengths measured in v3 at 850 and 1200 points, including trailing spaces.
    let narrow = [
      [13, 13, 16, 12, 13, 13, 16, 12, 13, 13, 16, 12, 13, 13, 16, 12, 13, 13, 10],
      [31, 30, 31, 31, 30], [24, 25, 23, 24, 25, 23, 24, 25, 23, 24, 12],
    ]
    let wide = [[44, 46, 44, 46, 44, 28], [94, 59], [72, 72, 72, 36]]
    var failures = [String]()
    let widths: [CGFloat] = [212.68, 165.03, 138.44, 106.34, 88.48, 72.03]
    guard textViews.count >= 3 + widths.count else { throw BundleFailure("Missing wrapped heading samples") }
    for (index, expected) in widths.enumerated() {
      let text = textViews[3 + index]
      guard let layout = text.layoutManager, let storage = text.textStorage else {
        throw BundleFailure("Missing heading layout")
      }
      let width = layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil).width
      if abs(width - expected) > 0.05 { failures.append("H\(index + 1) width \(width)") }
      if RichText.encode(storage) != samples[index].children { failures.append("H\(index + 1) text round trip") }
    }
    for (index, text) in textViews.prefix(3).enumerated() {
      guard let layout = text.layoutManager, let container = text.textContainer else {
        throw BundleFailure("Missing editor text container")
      }
      container.widthTracksTextView = false
      for (width, expected) in [(269.5, narrow), (773.6171875, wide), (267.5, narrow)] {
        container.size.width = width
        layout.ensureLayout(for: container)
        var lengths = [Int]()
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
          _, _, _, glyphs, _ in
          lengths.append(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).length)
        }
        if lengths != expected[index] { failures.append("block \(index) at \(width): \(lengths)") }
      }
    }
    if !failures.isEmpty { throw BundleFailure("Editor wrapping differs from v3: " + failures.joined(separator: ", ")) }
  }
  func headingMenuChecks() throws {
    guard let session = current, let trigger = formatButtons["heading"], let host = window.contentView else {
      throw BundleFailure("Missing heading menu trigger")
    }
    let original = session.document, saved = selection(), frame = window.frame, minimum = window.minSize
    defer {
      formatPopover?.close()
      window.minSize = minimum
      window.setFrame(frame, display: true)
      session.document = original
      session.undo.removeAllActions()
      render()
      restoreSelection(saved)
    }
    try checkHeadingLayout(session: session)
    try checkHeadingWrapping(session: session)
    func check(_ ok: Bool, _ message: String) throws {
      if !ok { throw BundleFailure("Heading menu: " + message) }
    }
    func open() throws -> FormatChoiceMenu {
      showHeadingPalette(trigger)
      guard let menu = formatPopover as? FormatChoiceMenu, menu.isShown else { throw BundleFailure("Heading menu did not open") }
      return menu
    }
    func key(_ code: UInt16, _ menu: FormatChoiceMenu) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: code), menu.handle(event) else { throw BundleFailure("Unrecognized heading menu key") }
    }
    var heading = JSONValue.paragraph("abc")
    heading["type"] = .string("heading")
    heading["attrs"] = .object(["level": .number(3)])
    let doc = JSONValue.object(["type": .string("doc"), "content": .array([heading, .paragraph("def")])])
    session.document = doc
    render()
    restoreSelection(EditorSelection(path: [0], range: .init(location: 1, length: 0)))
    let menu = try open()
    try check(window.firstResponder === focused && menu.rows[3].state == .on && menu.rows.count == 7, "mouse focus and active row")
    guard let panel = menu.contentViewController?.view else { throw BundleFailure("Missing menu view") }
    let anchor = host.convert(trigger.bounds, from: trigger)
    try check(menu.contentSize == NSSize(width: 178, height: 262) && abs(anchor.minX - panel.frame.maxX - 8) < 1,
      "menu dimensions and anchor spacing")
    for (i, row) in menu.rows.enumerated() {
      let r = panel.convert(row.bounds, from: row)
      try check(r == NSRect(x: 7, y: CGFloat(7 + i * 36), width: 164, height: 32), "row geometry")
      try check(row.font?.pointSize == 12, "uniform type size")
    }
    menu.rows[3].performClick(nil)
    try check(session.document == doc && !menu.isShown, "same heading closes without editing")
    window.makeFirstResponder(trigger)
    let keyboard = try open()
    try check(window.firstResponder === keyboard.rows[3], "keyboard opens on active row")
    for (keyCode, level): (UInt16, Int) in [(125, 4), (124, 5), (119, 6), (125, 0), (123, 6), (115, 0), (126, 6)] {
      try key(keyCode, keyboard)
      try check(window.firstResponder === keyboard.rows[level], "menu key \(keyCode)")
    }
    try key(53, keyboard)
    try check(!keyboard.isShown && window.firstResponder === trigger, "Escape restores keyboard trigger")
    for backward in [false, true] {
      window.makeFirstResponder(trigger)
      let tabMenu = try open()
      window.makeFirstResponder(tabMenu.rows[backward ? 0 : 6])
      guard let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: backward ? [.shift] : [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
        isARepeat: false, keyCode: 48) else { throw BundleFailure("Missing Tab") }
      let target: NSView? = backward ? todoPaneButton : currentTabButton
      try check(tabMenu.handle(tab) && !tabMenu.isShown && window.firstResponder === target, "Tab leaves the menu")
    }
    let reversed = DocumentSelection(anchor: 8, head: 2)
    applyDocumentSelection(reversed)
    let mixed = try open()
    try check(mixed.rows[0].state == .on, "mixed selection shows body")
    mixed.rows[0].performClick(nil)
    try check(session.document == doc && activeDocumentRange() == reversed, "mixed body selection is a no-op")
    let edit = try open()
    edit.rows[2].performClick(nil)
    try check(session.document.children.map(\.type) == ["heading", "heading", "paragraph"]
      && session.document.children.prefix(2).allSatisfy { $0["attrs"]["level"].int == 2 }
      && activeDocumentRange() == reversed, "convert selection and keep its direction")
    session.undo.undo()
    try check(session.document == doc, "heading change is one undo step")
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Checks/Fixtures/HeadingMenu.json")
    let cases = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: fixture))
    for item in cases {
      let before = item["before"], input = item["selection"]
      let name = item["name"].string
      session.document = before
      session.undo.removeAllActions()
      render()
      if input.type == "node" {
        let path = try TableStructureEditing.selectedNodePath(before, at: input["anchor"].int)
        if before.node(at: path).type == "kangarooInlineMath" {
          let parent = Array(path.dropLast())
          let pos = try DocumentModel.position(in: before, path: parent, offset: 0)
          restoreSelection(EditorSelection(path: parent, range: .init(location: input["anchor"].int - pos, length: 1), inlineMathNode: true))
        } else { selectMedia(path) }
      } else { restoreSelection(try editorSelection(input, in: before)) }
      let menu = try open()
      try check(menu.rows[item["checked"].int].state == .on, "initial heading \(name)")
      menu.rows[item["click"].int].performClick(nil)
      func canonical(_ value: JSONValue) -> JSONValue {
        guard case .object(var fields) = value else { return value }
        if fields["content"] != nil {
          fields["content"] = value.children.isEmpty ? nil : .array(value.children.map(canonical))
        }
        return .object(fields)
      }
      try check(canonical(session.document) == canonical(item["after"]), "v3 document \(name)")
      var actual = modelSelection()
      if inlineMathSelected, let range = activeDocumentRange() {
        actual = .object(["type": .string("node"), "anchor": .number(Decimal(range.from))])
      }
      try check(actual == item["result"], "v3 selection \(name): \(String(describing: actual))")
    }
    window.minSize = NSSize(width: 500, height: 160)
    var short = frame
    short.size.height = 220
    window.setFrame(short, display: true)
    host.layoutSubtreeIfNeeded()
    let constrained = try open()
    try check(constrained.contentSize.height == host.bounds.height - 16, "short-window menu height")
    window.makeFirstResponder(constrained.rows[0])
    try key(119, constrained)
    try check(constrained.rows[6].visibleRect.contains(constrained.rows[6].bounds), "last menu item scrolls fully into view")
    print("PASS native heading menu: v3 geometry, mouse/keyboard focus, wrap, mixed/reversed selections and short windows.")
  }
}
