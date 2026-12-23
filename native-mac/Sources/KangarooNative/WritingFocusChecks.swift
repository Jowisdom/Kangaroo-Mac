import AppKit
import KangarooCore

extension NativeApp {
  func writingFocusChecks() throws {
    guard let session = current else { throw BundleFailure("Missing editor") }
    let original = session.document, initial = selection()
    let suite = "KangarooFocus." + UUID().uuidString
    let oldDefaults = todoPreferences
    let defaults = UserDefaults(suiteName: suite)!
    todoPreferences = defaults
    defer {
      endWritingFocus()
      session.document = original
      todoPreferences = oldDefaults
      defaults.removePersistentDomain(forName: suite)
      render()
      restoreSelection(initial)
    }
    func check(_ value: @autoclosure () -> Bool, _ stage: String) throws {
      guard value() else { throw BundleFailure("Writing focus: " + stage) }
    }
    session.document = .object(["type": .string("doc"), "content": .array([
      .object(["type": .string("heading"), "attrs": .object(["level": .number(1)]),
        "content": .array([.text("海边 写作 🦘")])]), .paragraph("第一段  abc")
    ])])
    render()
    if visibleDetailPanel != .attachment { toggleDetailPanel(.attachment, persist: false) }
    showWorkspacePane()
    let hidden = formatScroll!.isHidden
    let caret = EditorSelection(path: [1], range: NSRange(location: 1, length: 2))
    restoreSelection(caret)
    let keys = [Self.detailLayoutKey, "codex.toolbar.visibility.v1", "codex.sidebar.visibility.v1"]
    let layout = keys.map { defaults.string(forKey: $0) }
    toggleWritingFocus()
    try check(writingFocus != nil && navigationChrome?.isHidden == true && rightRail?.isHidden == true
      && !navigationExpanded && visibleDetailPanel == nil && formatScroll?.isHidden == true, "hidden panes")
    try check(selection() == caret, "selection")
    let deadline = Date().addingTimeInterval(3)
    while writingFocus?.size.stringValue.isEmpty == true && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.03))
    }
    try check(writingFocus?.size.stringValue.contains("11") == true, "count non-whitespace graphemes")
    guard let controls = writingFocus, controls.leave.window === window,
      controls.leave.visibleRect.width > 40, controls.size.visibleRect.width > 12,
      !window.isTitleBackground(controls.leave.convert(NSPoint(x: 8, y: 8), to: nil))
    else { throw BundleFailure("Writing focus controls are not visible in the title bar") }
    try check(editorPage.bounds.width <= 761 && abs(documentSplit.bounds.width - window.contentView!.bounds.width) < 3,
      "full-width canvas and readable text measure")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-writing-focus.png")
    writingFocus?.leave.performClick(nil)
    try check(writingFocus == nil && navigationExpanded && visibleDetailPanel == .attachment
      && formatScroll?.isHidden == hidden && selection() == caret, "restore panes and selection")
    try check(layout == keys.map { defaults.string(forKey: $0) }, "focus changed saved preferences")
    toggleWritingFocus()
    showSearch()
    try check(writingFocus == nil && navigationExpanded && !searchSidebar.view.isHidden, "search reveals workspace")
    hideSearch()
    toggleWorkspacePane()
    toggleDetailPanel(.attachment, persist: false)
    toggleWritingFocus()
    endWritingFocus()
    try check(!navigationExpanded && visibleDetailPanel == nil, "preserve collapsed layout")
    print("PASS Writing Focus: visible exit, pane restore, selection, word layout, Unicode character count and temporary settings.")
  }
}
