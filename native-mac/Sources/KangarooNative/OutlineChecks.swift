import AppKit
import KangarooCore

extension NativeApp {
  func outlineChecks() throws {
    guard let session = current else { throw BundleFailure("No document for outline checks") }
    let oldDocument = session.document, oldSelection = selection(), oldSessions = sessions
    let oldIndex = activeIndex, oldSettings = outline.settings
    let oldTheme = NativeTheme.current.id
    let oldScrollerStyle = editorScroll.scrollerStyle
    let oldPreferences = outlinePreferences
    let preferenceSuite = "KangarooNative.outline-check.\(UUID().uuidString)"
    guard let preferences = UserDefaults(suiteName: preferenceSuite) else {
      throw BundleFailure("No isolated outline preferences")
    }
    outlinePreferences = preferences
    let other = try Session.untitled()
    defer {
      if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
      outlinePreferences = oldPreferences
      preferences.removePersistentDomain(forName: preferenceSuite)
      outline.dismiss()
      outline.settings = oldSettings
      editorScroll.scrollerStyle = oldScrollerStyle
      sessions = oldSessions
      activeIndex = oldIndex
      session.document = oldDocument
      session.undo.removeAllActions()
      other.removeUntitledBackingStore()
      applyTheme(oldTheme, persist: false)
      restoreSelection(oldSelection)
    }
    func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
      guard condition() else { throw BundleFailure("Outline: " + label) }
    }
    func layout() {
      window.contentView?.layoutSubtreeIfNeeded()
      outline.layoutSubtreeIfNeeded()
      outline.table.layoutSubtreeIfNeeded()
    }
    func settle(_ interval: TimeInterval = 0.30) {
      RunLoop.current.run(until: Date().addingTimeInterval(interval))
      layout()
    }
    func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: type == .mouseMoved ? 0 : 1, pressure: 0)!
    }
    func click(_ point: NSPoint) {
      window.postEvent(mouse(.leftMouseUp, at: point), atStart: true)
      window.sendEvent(mouse(.leftMouseDown, at: point))
      if let up = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
        window.sendEvent(up)
      }
    }
    func row(_ index: Int) throws -> OutlineRow {
      layout()
      guard let view = outline.table.view(atColumn: 0, row: index, makeIfNecessary: true) as? OutlineRow
      else { throw BundleFailure("Outline row \(index) is missing") }
      return view
    }
    func caret(_ path: [Int], offset: Int = 0) {
      restoreSelection(EditorSelection(path: path, range: NSRange(location: offset, length: 0)))
    }
    func heading(_ title: String, _ level: Int) -> JSONValue {
      .object(["type": .string("heading"), "attrs": .object(["level": .number(Decimal(level))]), "content": .array([.text(title)])])
    }
    func document(_ nodes: [JSONValue]) -> JSONValue {
      .object(["type": .string("doc"), "content": .array(nodes)])
    }

    let paragraphs = (1...44).map { JSONValue.paragraph("正文段落 \($0) · Outline scroll fixture") }
    let task = JSONValue.object(["type": .string("taskList"), "content": .array([
      .object(["type": .string("taskItem"), "attrs": .object(["checked": .bool(false), "headingLevel": .number(3), "id": .string("outline-task")]),
        "content": .array([.paragraph("待办标题"), .paragraph("待办详情")])]),
    ])])
    let quote = JSONValue.object(["type": .string("blockquote"), "content": .array([heading("引用里的标题", 4)])])
    let code = JSONValue.object(["type": .string("codeBlock"), "content": .array([.text("# 代码里的井号")])])
    let taskPath = [paragraphs.count + 2, 0, 0]
    let lastPath = [paragraphs.count + 5]
    outline.settings = OutlineAppearance()
    session.document = document([heading("文档标题", 1), heading("重复标题", 2)] + paragraphs + [task, quote, code, heading("重复标题", 2)] + paragraphs)
    render()
    caret([0])
    layout()
    try check(outline.headings.map(\.level) == [1, 2, 3, 4, 2], "document, task and nested headings keep their order")
    try check(outline.headings[2].path == taskPath && outline.headings[2].title == "待办标题", "task heading points to its first text block")
    try check(outline.miniature.headings.count == 5 && !outline.isExpanded && outline.activePath == [0], "compact current-section display")
    for style in [NSScroller.Style.legacy, .overlay] {
      editorScroll.scrollerStyle = style
      layout()
      guard let scroller = editorScroll.verticalScroller else { throw BundleFailure("Missing editor scrollbar") }
      let track = scroller.convert(scroller.bounds, to: outline.superview)
      let miniature = outline.convert(outline.miniature.frame, to: outline.superview)
      let clip = editorScroll.contentView.convert(editorScroll.contentView.bounds, to: outline.superview)
      try check(!track.isEmpty && miniature.maxX <= min(track.minX, clip.maxX) + 0.5,
        "miniature clears the scrollbar and stays within the editor viewport (\(style.rawValue))")
      try check(outline.hitTest(NSPoint(x: track.midX, y: miniature.midY)) == nil,
        "scrollbar track stays outside the outline hit target (\(style.rawValue))")
    }
    editorScroll.scrollerStyle = oldScrollerStyle
    layout()
    let miniCenter = NSPoint(x: outline.miniature.frame.midX, y: outline.miniature.frame.midY)
    try check(outline.hitTest(outline.convert(miniCenter, to: outline.superview)) === outline.miniature
      && outline.hitTest(outline.convert(NSPoint(x: 2, y: 2), to: outline.superview)) == nil,
      "compact target receives clicks and the overlay passes other clicks to the editor")
    let windowPoint = outline.convert(miniCenter, to: nil)
    let hover = mouse(.mouseMoved, at: windowPoint)
    outline.mouseMoved(with: hover)
    settle()
    try check(outline.isExpanded && !outline.drawer.isHidden, "moving over the miniature opens the drawer")
    guard let paragraph = textViews.first(where: { $0.nodePath == [2] }) else {
      throw BundleFailure("Missing outline test paragraph")
    }
    let editorPoint = paragraph.convert(NSPoint(x: 12, y: paragraph.bounds.midY), to: nil)
    outline.mouseMoved(with: mouse(.mouseMoved, at: editorPoint))
    settle(0.45)
    try check(!outline.isExpanded && outline.drawer.isHidden, "moving away closes an unpinned drawer")
    outline.miniature.performClick(nil)
    settle()
    click(editorPoint)
    try check(!outline.isExpanded && focused === paragraph, "one outside click closes a pinned drawer and places the caret")
    settle()
    outline.mouseMoved(with: hover)
    settle()
    try check(outline.isExpanded && !outline.drawer.isHidden, "hover works again immediately after an outside click")
    try check(outline.hitTest(outline.convert(miniCenter, to: outline.superview)) !== outline.miniature,
      "the covered miniature does not intercept drawer content")
    click(outline.toggleAll.convert(NSPoint(x: outline.toggleAll.bounds.midX, y: outline.toggleAll.bounds.midY), to: nil))
    try check(outline.isExpanded && outline.visibleHeadings.count == 1, "inside click folds without dismissing")
    outline.toggleAll.performClick(nil)
    outline.setHover(false)
    click(editorPoint)
    try check(!outline.isExpanded, "outside click closes a preview even during its exit delay")
    settle()
    outline.mouseMoved(with: hover)
    outline.windowResignedKey()
    try check(!outline.isExpanded, "a preview closes on window deactivation without a mouse exit")
    settle()
    caret([0])
    outline.miniature.performClick(nil)
    settle()
    try check(outline.isExpanded && abs(outline.drawer.frame.maxX - outline.bounds.maxX) < 1
      && abs(outline.drawer.frame.width - 340) < 1, "click pins a drawer at the right editor edge")
    let drawerEdge = outline.convert(NSPoint(x: outline.bounds.maxX + 1, y: outline.drawer.frame.midY), to: outline.superview)
    try check(outline.hitTest(drawerEdge) == nil, "open outline passes clicks outside the editor to the scrollbar")

    let first = try row(1)
    first.disclosure.performClick(nil)
    try check(outline.visibleHeadings.map(\.path) == [[0], [1], lastPath], "a collapsed heading hides descendants in the drawer and miniature")
    outline.toggleAll.performClick(nil)
    try check(outline.visibleHeadings.count == 5, "expand all opens a partially collapsed outline")
    outline.toggleAll.performClick(nil)
    try check(outline.visibleHeadings.map(\.path) == [[0]], "collapse all preserves only top-level branches")
    outline.toggleAll.performClick(nil)
    let last = try row(4)
    last.titleButton.performClick(nil)
    try check(focused?.nodePath == lastPath && focused?.selectedRange().location == 0
      && outline.activePath == lastPath && editorScroll.contentView.bounds.minY > 500,
      "clicking a repeated title jumps to its exact location and updates the viewport")
    settle(0.75)
    editorScroll.contentView.scroll(to: .zero)
    editorScroll.reflectScrolledClipView(editorScroll.contentView)
    settle(0.15)
    // H2 starts at 84.5pt, below v3's 80pt activation threshold.
    try check(outline.activePath == [0], "scrolling to the top restores the document heading")
    editorScroll.contentView.scroll(to: NSPoint(x: 0, y: 48))
    editorScroll.reflectScrolledClipView(editorScroll.contentView)
    settle(0.15)
    try check(outline.activePath == [1], "scrolling H2 into the active region updates the outline")
    caret(taskPath)
    try check(outline.activePath == taskPath, "caret movement updates the current heading")
    let savedName = outline.headings[2].title
    focused?.insertText("紧急 ", replacementRange: NSRange(location: NSNotFound, length: 0))
    settle(0.18)
    try check(outline.headings[2].title == "紧急 " + savedName, "unsaved heading edits update the outline")
    session.undo.undo()
    try check(outline.headings[2].title == savedName, "undo refreshes the outline")

    let activeAttachmentPane = attachmentPane.superview != nil
    toggleAttachmentPane()
    layout()
    try check(outline.isExpanded && (attachmentPane.superview != nil) != activeAttachmentPane
      && abs(outline.frame.maxX + editorScroll.viewportTrailingInset - editorScroll.frame.maxX) < 1,
      "the editor overlay tracks a separate attachment pane and scrollbar")
    toggleAttachmentPane()
    layout()
    other.document = document([heading("另一份文档", 1)])
    sessions.append(other)
    activateSession(other)
    try check(outline.headings.map(\.title) == ["另一份文档"] && !outline.toggleAll.isEnabled, "tab switch uses the active document")
    other.document = document([.paragraph("没有标题")])
    render()
    try check(outline.miniature.isHidden && outline.isExpanded, "pinned drawer shows an empty state when a changed document has no headings")
    activateSession(session)
    let initialHeight = outline.drawer.frame.height
    let initialWidth = outline.miniature.frame.width
    outline.settings = OutlineAppearance(opacity: 0, height: 50, lineLength: 150)
    layout()
    let background = outline.drawer.subviews[1]
    try check(abs(outline.drawer.frame.height / initialHeight - 0.5) < 0.01
      && abs((outline.miniature.frame.width - 8) / (initialWidth - 8) - 1.5) < 0.01,
      "height and line-length settings affect geometry independently")
    try check(background.layer?.backgroundColor?.alpha == 0
      && outline.drawer.subviews.first is NSVisualEffectView && outline.table.alphaValue == 1,
      "opacity changes only the background tint and preserves blur and text")

    func openSettings() throws -> (NSWindow, NSSlider) {
      func sliders(in view: NSView) -> [NSSlider] {
        if let slider = view as? NSSlider { return [slider] }
        return view.subviews.flatMap(sliders)
      }
      showOutlineSettings()
      settle()
      guard let sheet = window.attachedSheet, let content = sheet.contentView,
        let slider = sliders(in: content).first(where: { $0.accessibilityLabel() == "展开面板背景不透明度" })
      else { throw BundleFailure("Missing native outline settings slider") }
      return (sheet, slider)
    }
    let (cancelSheet, cancelSlider) = try openSettings()
    cancelSlider.integerValue = 71
    _ = cancelSlider.sendAction(cancelSlider.action, to: cancelSlider.target)
    try check(outline.settings.opacity == 71, "the settings slider previews the new opacity")
    window.endSheet(cancelSheet, returnCode: .alertSecondButtonReturn)
    settle()
    try check(outline.settings.opacity == 0 && preferences.data(forKey: OutlineAppearance.preference) == nil,
      "cancelling settings restores the previous appearance")
    let (saveSheet, saveSlider) = try openSettings()
    saveSlider.integerValue = 60
    _ = saveSlider.sendAction(saveSlider.action, to: saveSlider.target)
    window.endSheet(saveSheet, returnCode: .alertFirstButtonReturn)
    settle()
    try check(OutlineAppearance.load(from: preferences) == OutlineAppearance(opacity: 60, height: 50, lineLength: 150),
      "saving settings preserves new values for the next launch")

    outline.settings = OutlineAppearance()
    applyTheme("light-snow", persist: false)
    caret([1])
    settle()
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-outline.png")
    outline.miniature.performClick(nil)
    settle()
    try check(!outline.isExpanded, "a second click closes the pinned drawer")
    if CommandLine.arguments.contains("--outline-only") {
      editorScroll.scrollerStyle = .legacy
      settle()
      try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-outline-scrollbar.png")
      editorScroll.scrollerStyle = oldScrollerStyle
      layout()
    }
    outline.miniature.performClick(nil)
    if let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false, keyCode: 53) {
      window.sendEvent(escape)
    }
    try check(!outline.isExpanded, "Escape closes the drawer while the editor has focus")
    print("PASS native outline: editor-edge miniature and drawer, task/nested headings, folding, exact jumps, viewport/caret sync, unsaved edits/undo, independent sidebar, tab isolation, appearance and theme.")
  }
}
