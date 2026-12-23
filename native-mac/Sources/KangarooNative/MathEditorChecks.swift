import AppKit
import KangarooCore

extension NativeApp {
  func mathEditorChecks() throws {
    guard let session = current else { return }
    let original = session.document
    defer {
      mathEditor?.close()
      session.document = original
      session.undo.removeAllActions()
      render()
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Math: " + label) }
    }
    let formulas = [
      #"x^2 + y_1"#, #"\frac{-b\pm\sqrt{b^2-4ac}}{2a}"#,
      #"\sum_{n=1}^{\infty}\frac{1}{n^2}=\frac{\pi^2}{6}"#, #"\int_0^1 x^2\,dx=\frac13"#,
      #"\begin{pmatrix}a&b\\c&d\end{pmatrix}"#,
    ]
    for latex in formulas {
      let result = MathRendering.render(latex, size: 22, block: true)
      try check(
        result.error == nil && result.image.size.width > 10 && result.image.size.height > 15,
        "typeset " + latex)
      try check(result.image.tiffRepresentation != nil, "drawable native math")
    }
    try check(
      MathRendering.render(#"\unknownKangaroo{x}"#, size: 18, block: false).error != nil,
      "unsupported command is explicit")
    try compactMathPanelChecks()
    let inline: JSONValue = .object([
      "type": .string("kangarooInlineMath"),
      "attrs": .object([
        "latex": .string(formulas[1]), "delimiter": .string("dollar"), "future": .number(42),
      ]),
    ])
    let block: JSONValue = .object([
      "type": .string("kangarooBlockMath"),
      "attrs": .object(["latex": .string(formulas[2]), "delimiter": .string("bracket")]),
    ])
    let paragraph: JSONValue = .object([
      "type": .string("paragraph"), "content": .array([.text("公式 "), inline, .text(" 后文")]),
    ])
    for (raw, unchanged): (JSONValue, Bool) in [
      (.null, true), (.number(0), true), (.bool(false), true), (.string(""), true),
      (.array([.string("bracket")]), true), (.bool(true), false), (.number(7), false),
      (.object([:]), false), (.array([]), false), (.string("Dollar"), false),
    ] {
      var legacy = block
      legacy["attrs"]["delimiter"] = raw
      session.document = .object(["type": .string("doc"), "content": .array([legacy, .paragraph()])])
      render()
      openMathEditor(path: [0], block: true)
      try check(mathEditor?.delimiterPicker.indexOfSelectedItem == 0, "legacy delimiter defaults to bracket")
      mathEditor?.save()
      try check(session.document.node(at: [0])["attrs"]["delimiter"] == (unchanged ? raw : .string("bracket")),
        "legacy delimiter matches v3 save normalization")
    }
    session.document = .object([
      "type": .string("doc"), "content": .array([paragraph, block, .paragraph("继续编辑")]),
    ])
    session.undo.removeAllActions()
    render()
    try check(
      RichText.encode(RichText.decode(paragraph)) == paragraph.children,
      "math attachment roundtrip retains complete node")
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 3, length: 1)))
    let before = session.document
    try commitMath(
      #"\sqrt{x}"#, delimiter: "dollar", path: [0, 1], block: false, range: nil, session: session, before: selection())
    try check(
      session.document.node(at: [0, 1])["attrs"]["future"].int == 42
        && session.document.node(at: [0, 1])["attrs"]["delimiter"].string == "dollar",
      "edit preserves delimiter and opaque attributes")
    session.undo.undo()
    try check(session.document == before, "formula edit one undo")
    session.undo.redo()
    openMathEditor(path: [0, 1], block: false)
    try check(mathEditor?.delimiterPicker.itemTitles == [#"\( … \)"#, "$ … $"]
      && mathEditor?.delimiterPicker.indexOfSelectedItem == 1, "inline dollar selection")
    let inlineBefore = session.document
    mathEditor?.delimiterPicker.selectItem(at: 0)
    mathEditor?.cancel()
    try check(session.document == inlineBefore, "cancel discards a delimiter change")
    openMathEditor(path: [0, 1], block: false)
    mathEditor?.delimiterPicker.selectItem(at: 0)
    mathEditor?.save()
    try check(try Markdown.render(session.document.node(at: [0, 1])) == #"\(\sqrt{x}\)"#
      && session.document.node(at: [0, 1])["attrs"]["future"].int == 42, "inline delimiter-only save")
    session.undo.undo()
    try check(session.document == inlineBefore, "undo delimiter-only edit")
    openMathEditor(path: [1], block: true)
    try check(mathEditor?.delimiterPicker.itemTitles == [#"\[ … \]"#, "$$ … $$"]
      && mathEditor?.delimiterPicker.indexOfSelectedItem == 0, "block bracket selection")
    mathEditor?.delimiterPicker.selectItem(at: 1)
    mathEditor!.source.string = formulas[4]
    mathEditor!.updatePreview()
    try check(
      mathEditor!.preview.image != nil && !mathEditor!.status.stringValue.contains("提示"),
      "live native preview")
    try mediaScreenshot(
      mathEditor!.window!.contentView!, path: "/private/tmp/kangaroo-native-math-editor.png")
    mathEditor!.save()
    try check(
      try Markdown.render(session.document.node(at: [1])) == "$$\n" + formulas[4] + "\n$$", "block Markdown delimiter and source"
    )
    restoreSelection(EditorSelection(path: [2], range: NSRange(location: 0, length: 0)))
    let insertionBefore = session.document
    try commitMath(
      "a+b", delimiter: "bracket", path: nil, block: false, range: activeDocumentRange(), session: session,
      before: selection())
    try check(
      session.document.node(at: [2]).children.first?.type == "kangarooInlineMath",
      "insert inline at caret")
    try check(
      focused?.nodePath == [2] && focused?.selectedRange() == NSRange(location: 0, length: 1),
      "inserted inline formula selected")
    session.undo.undo()
    try check(session.document == insertionBefore, "insertion undo")
    for block in [false, true] {
      session.document = .object(["type": .string("doc"), "content": .array([.paragraph(), .paragraph("后文")])])
      render()
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
      if block { insertBlockMath() } else { insertInlineMath() }
      try check(mathEditor?.delimiterPicker.indexOfSelectedItem == 0, "new formula defaults to bracket")
      let unchanged = session.document
      mathEditor?.source.string = "  "
      mathEditor?.save()
      try check(mathEditor?.saveButton.isEnabled == false && session.document == unchanged, "blank formula stays in editor")
      if !block {
        mathEditor?.source.string = "x\ny"
        mathEditor?.save()
        try check(mathEditor?.saveButton.isEnabled == false && session.document == unchanged, "multiline inline formula stays in editor")
      }
      mathEditor?.source.string = "a+b"
      mathEditor?.delimiterPicker.selectItem(at: 1)
      mathEditor?.save()
      let path = block ? [0] : [0, 0]
      try check(try Markdown.render(session.document.node(at: path)) == (block ? "$$\na+b\n$$" : "$a+b$")
        && session.document.children.count == 2, "new dollar formula and following paragraph")
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".kangaroo")
      defer { try? FileManager.default.removeItem(at: url) }
      let store = try BundleStore.create(at: url)
      try store.save(session.document)
      let reopened = try BundleStore.openCompatible(url)
      try check(reopened.originalDocument == session.document, "delimiter survives Kangaroo save and reopen")
    }
    for list in ["bulletList", "orderedList", "taskList"] {
      let item: JSONValue = .object(["type": .string(list == "taskList" ? "taskItem" : "listItem"), "content": .array([.paragraph()])])
      let listNode: JSONValue = .object(["type": .string(list), "content": .array([item])])
      session.document = .object(["type": .string("doc"), "content": .array([listNode])])
      render()
      restoreSelection(EditorSelection(path: [0, 0, 0], range: .init(location: 0, length: 0)))
      insertBlockMath()
      mathEditor?.source.string = "x"
      mathEditor?.delimiterPicker.selectItem(at: 1)
      mathEditor?.save()
      try DocumentModel.validate(session.document)
      try check(session.document.node(at: [0, 0, 0]).type == "paragraph"
        && session.document.node(at: [0, 0, 1])["attrs"]["delimiter"].string == "dollar", "list keeps its required first paragraph")
    }
    window.contentView?.layoutSubtreeIfNeeded()
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-math.png")
    print(
      "PASS native math: fractions, roots, sums, integrals, matrices, baseline attachments, source metadata, editor preview, save and undo"
    )
  }

  private func compactMathPanelChecks() throws {
    let language = NativeLanguage.current
    defer { NativeLanguage.current = language; window.makeKeyAndOrderFront(nil) }
    func checkPreviewInk(_ editor: MathEditorController, dark: Bool) throws {
      guard let bytes = editor.preview.image?.tiffRepresentation,
        let bitmap = NSBitmapImageRep(data: bytes) else { throw BundleFailure("Missing preview image") }
      for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide {
          guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
            pixel.alphaComponent > 0.75 else { continue }
          guard dark ? pixel.redComponent > 0.65 : pixel.redComponent < 0.35 else {
            throw BundleFailure("Unreadable equation after changing appearance")
          }
          return
        }
      }
      throw BundleFailure("No visible equation glyphs")
    }
    var inlineHeight: CGFloat = 0
    for block in [false, true] {
      NativeLanguage.current = block ? "en" : "zh"
      let editor = MathEditorController(latex: #"e^{i\pi} + 1 = 0"#, delimiter: "bracket",
        block: block, editingExisting: block)
      guard let panel = editor.window, let view = panel.contentView else { throw BundleFailure("Missing math panel") }
      defer { if panel.isVisible { editor.close() } }
      var saved: String?, closed = false
      editor.onSave = { latex, _ in saved = latex; return true }
      editor.onClose = { closed = true }
      panel.appearance = NSAppearance(named: block ? .darkAqua : .aqua)
      panel.center()
      editor.showWindow(nil)
      panel.makeFirstResponder(editor.source)
      view.layoutSubtreeIfNeeded()
      guard view.bounds.width <= 520, view.bounds.height <= 250,
        editor.deleteButton.isHidden == !block, editor.saveButton.title.hasPrefix(block ? "Save" : "保存")
      else { throw BundleFailure("Compact math panel size, language or delete action") }
      func key(_ code: UInt16, _ text: String, _ modifiers: NSEvent.ModifierFlags = []) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
          characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
        else { throw BundleFailure("Math key fixture") }
        panel.sendEvent(event)
      }
      if !block {
        inlineHeight = view.bounds.height
        try mediaScreenshot(view, path: "/private/tmp/kangaroo-native-math-inline.png")
        try checkPreviewInk(editor, dark: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        try mediaScreenshot(view, path: "/private/tmp/kangaroo-native-math-inline-dark.png")
        try checkPreviewInk(editor, dark: true)
        editor.source.string = "a\nb"
        editor.updatePreview()
        guard !editor.saveButton.isEnabled else { throw BundleFailure("Multiline inline equation accepted") }
        try mediaScreenshot(view, path: "/private/tmp/kangaroo-native-math-invalid.png")
        try key(53, "\u{1b}")
        guard closed, saved == nil else { throw BundleFailure("Escape did not cancel the math edit") }
        continue
      }
      guard view.bounds.height > inlineHeight else { throw BundleFailure("No extra room for display equations") }
      panel.setContentSize(panel.contentMinSize)
      let long = (1...30).map { "x_{\($0)}" }.joined(separator: " + ")
      editor.source.string = long
      editor.updatePreview()
      view.layoutSubtreeIfNeeded()
      try mediaScreenshot(view, path: "/private/tmp/kangaroo-native-math-long.png")
      try checkPreviewInk(editor, dark: true)
      guard let scroll = editor.preview.enclosingScrollView, let canvas = scroll.documentView,
        canvas.bounds.width > scroll.contentSize.width, scroll.contentSize.width > 0,
        [editor.delimiterPicker, editor.saveButton, editor.deleteButton].allSatisfy({
          !$0.visibleRect.isEmpty && $0.visibleRect.width >= $0.bounds.width - 1
        }) else { throw BundleFailure("Long math preview or controls clipped at minimum size") }
      let end = canvas.bounds.width - scroll.contentSize.width
      scroll.contentView.scroll(to: .init(x: end, y: scroll.contentView.bounds.minY))
      guard scroll.contentView.bounds.minX >= end - 1 else { throw BundleFailure("Cannot reach end of equation") }
      editor.source.string = "x"
      editor.updatePreview()
      view.layoutSubtreeIfNeeded()
      guard canvas.frame.width <= scroll.contentSize.width + 1,
        scroll.contentView.bounds.minX == 0 else { throw BundleFailure("Short formula retained the previous offset") }
      editor.source.string = long
      editor.updatePreview()
      try key(36, "\r", .command)
      guard closed, saved == long else { throw BundleFailure("Command-Return did not preserve long LaTeX") }
    }
  }
}

extension NativeApp {
  func mathDeletionChecks() throws {
    guard let session = current else { throw BundleFailure("Missing test document") }
    let original = session.document
    defer {
      mathEditor?.close()
      session.document = original
      session.undo.removeAllActions()
      render()
    }
    // Captured by clicking the delete button in the v3.0 macOS renderer.
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Checks/Fixtures/FormulaDeletion.json")
    let cases = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: fixture))
    func normalized(_ value: JSONValue) -> JSONValue {
      guard case .object(var fields) = value else { return value }
      if fields["content"] != nil {
        fields["content"] = value.children.isEmpty ? nil : .array(value.children.map(normalized))
      }
      return .object(fields)
    }
    for item in cases {
      let name = item["name"].string
      func check(_ result: Bool, _ label: String) throws {
        if !result { throw BundleFailure("Formula deletion " + name + ": " + label) }
      }
      let before = item["before"]
      let path = item["path"].array.map(\.int)
      let block = before.node(at: path).type == "kangarooBlockMath"
      session.document = before
      session.undo.removeAllActions()
      render()
      openMathEditor(path: path, block: block)
      guard let editor = mathEditor else { throw BundleFailure("Missing formula panel") }
      editor.source.string = ""
      editor.updatePreview()
      try check(!editor.deleteButton.isHidden && !editor.saveButton.isEnabled, "invalid draft keeps deletion available")
      editor.deleteButton.performClick(nil)
      let after = normalized(item["after"])
      let expected = item["selection"]
      func verifyAfter() throws {
        try check(normalized(session.document) == after, "document")
        let range = activeDocumentRange()
        try check(range?.from == expected["anchor"].int && (selectedMediaPath != nil) == (expected.type == "node"),
          "selection expected \(expected) got \(String(describing: range))")
      }
      try check(mathEditor == nil, "deletion dismisses panel")
      try verifyAfter()
      session.undo.undo()
      try check(session.document == before && (block ? selectedMediaPath == path : inlineMathSelected), "undo restores formula selection")
      session.undo.redo()
      try verifyAfter()
    }
    openMathEditor(path: nil, block: false)
    guard mathEditor?.deleteButton.isHidden == true else { throw BundleFailure("New formula has a delete action") }
    print("PASS native formula deletion: \(cases.count) v3.0 documents, selections, undo and redo.")
  }
}
