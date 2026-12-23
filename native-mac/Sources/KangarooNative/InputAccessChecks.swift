import AppKit
import KangarooCore

extension NativeApp {
  func inputAccessChecks() throws {
    guard NativeRuntime.checking else { throw BundleFailure("Isolated input checks only") }
    let old = sessions, oldIndex = activeIndex, oldLocale = NativeLanguage.current
    let draft = try Session.untitled()
    defer {
      quickOpenPanel?.cancelOperation(nil)
      documentFind.dismiss()
      sessions = old; activeIndex = oldIndex
      NativeLanguage.current = oldLocale
      buildMenu()
      render()
      draft.removeUntitledBackingStore()
    }
    func check(_ value: @autoclosure () -> Bool, _ stage: String) throws {
      if !value() { throw BundleFailure("Input and accessibility: " + stage) }
    }
    func f6(_ shift: Bool = false) -> Bool {
      let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: shift ? [.function, .shift] : [.function], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "\u{f709}", charactersIgnoringModifiers: "\u{f709}",
        isARepeat: false, keyCode: 97)!
      let before = window.firstResponder
      if (before as? NSTextView)?.hasMarkedText() == true { return cycleEditorRegion(event) }
      window.sendEvent(event)
      return window.firstResponder !== before
    }
    let heading = JSONValue.object(["type": .string("heading"), "attrs": .object(["level": .number(2)]),
      "content": .array([.text("写作计划")])])
    let initial = JSONValue.object(["type": .string("doc"), "content": .array([heading, .paragraph("出发 🦘")])])
    draft.document = initial
    sessions = [draft]; activeIndex = 0
    NativeLanguage.current = "zh"
    buildMenu()
    render()
    restoreSelection(.init(path: [1], range: .init(location: 0, length: 0)))
    window.contentView?.layoutSubtreeIfNeeded()
    guard let editor = focused else { throw BundleFailure("No editor") }
    try check(editor.accessibilityLabel() == "正文段落" &&
      textViews.first?.accessibilityLabel() == "2 级标题", "Chinese structure labels")
    try check(f6() && window.firstResponder !== editor, "F6 leaves editor")
    try check(f6(true) && window.firstResponder === editor, "Shift-F6 returns to caret")
    let none = NSRange(location: NSNotFound, length: 0)
    editor.setMarkedText("chong", selectedRange: .init(location: 5, length: 0), replacementRange: none)
    editor.setMarkedText("chong qing", selectedRange: .init(location: 10, length: 0), replacementRange: none)
    showQuickOpen()
    try check(!f6() && editor.hasMarkedText() && draft.document == initial && quickOpenPanel == nil,
      "candidate composition stays inside the editor")
    editor.insertText("重庆", replacementRange: none)
    try check(!editor.hasMarkedText() && pendingComposition == nil && editor.string == "重庆出发 🦘", "commit composed Chinese")
    draft.undo.undo()
    try check(draft.document == initial, "one undo restores precomposition text")
    NativeLanguage.current = "en"
    buildMenu()
    render()
    restoreSelection(.init(path: [1], range: .init(location: 0, length: 0)))
    try check(focused?.accessibilityLabel() == "Paragraph" &&
      textViews.first?.accessibilityLabel() == "Heading level 2", "localized structure labels")
    showQuickOpen()
    guard let panel = quickOpenPanel else { throw BundleFailure("Quick Open unavailable") }
    let limit = Date().addingTimeInterval(3)
    while panel.input.currentEditor() == nil && Date() < limit {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let field = panel.input.currentEditor() as? NSTextView else { throw BundleFailure("Missing search field") }
    field.setMarkedText("qing", selectedRange: .init(location: 4, length: 0), replacementRange: none)
    panel.accept()
    try check(quickOpenPanel === panel && field.hasMarkedText() && panel.sheetParent != nil, "candidate cannot open note")
    field.unmarkText()
    panel.cancelOperation(nil)
    print("PASS native input and accessibility: F6 and Shift-F6 focus, bilingual block context, marked Chinese and undo, Quick Open candidate guard.")
  }
}
