import AppKit
import KangarooCore

extension NativeApp {
  func editorPolishChecks() throws {
    let priorSessions = sessions, priorIndex = activeIndex
    let priorWorkspace = workspace, priorFolder = selectedWorkspaceEntry
    let priorCollapsed = expandedWorkspaceFolders
    let priorSelection = selection()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kangaroo-polish-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let board = NSPasteboard.withUniqueName()
    defer {
      board.releaseGlobally()
      sessions = priorSessions; activeIndex = priorIndex
      workspace = priorWorkspace; selectedWorkspaceEntry = priorFolder
      expandedWorkspaceFolders = priorCollapsed
      reloadWorkspaceTree()
      render()
      restoreSelection(priorSelection)
      try? FileManager.default.removeItem(at: directory)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Editor polish: " + label) }
    }
    func row(_ url: URL) -> WorkspaceTreeButton? {
      tree.arrangedSubviews.first { $0.identifier?.rawValue == url.path } as? WorkspaceTreeButton
    }
    func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
      (view as? T).map { [$0] } ?? view.subviews.flatMap { descendant(type, in: $0) }
    }
    let root = directory.appendingPathComponent("写作空间", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    workspace = root
    selectedWorkspaceEntry = nil
    expandedWorkspaceFolders = []
    reloadWorkspaceTree()
    let folder = try createWorkspaceEntry(.folder, named: "随手记", in: root)
    let category = try createWorkspaceEntry(.folder, named: "工作", in: folder)
    let note = try createWorkspaceEntry(.document, named: "写作测试.kangaroo", in: category)
    openWorkspaceDocument(note)
    guard let session = current else { throw BundleFailure("Workspace-created document was not opened") }
    try check(session.store.url.path == note.path, "document opens from the chosen category")
    try check(try BundleStore(url: note).originalDocument.children.first?.type == "heading", "new bundle has its original-style title")
    try check(row(folder) != nil && row(category) != nil && row(note)?.state == .on,
      "nested tree is visible and selected (\(tree.arrangedSubviews.compactMap { $0.identifier?.rawValue }))")
    row(folder)?.performClick(nil)
    try check(row(category) == nil && row(note) == nil && row(folder) != nil, "collapse hides descendants")
    row(folder)?.performClick(nil)
    try check(row(category) != nil && row(note) != nil, "expand restores nested rows")
    let entries = workspaceContextMenu(for: WorkspaceFiles.entry(category)!).items
    try check(entries.first?.representedObject as? URL == category && entries.contains { $0.submenu != nil },
      "nested creation and sorting menu targets")
    let originalBytes = try Data(contentsOf: note.appendingPathComponent("document.json"))
    for (name, parent) in [("写作测试", category), ("../出界", category), ("包内不新建", note)] {
      let result = try? createWorkspaceEntry(.document, named: name, in: parent)
      try check(result == nil, "invalid, duplicate or package-internal creation was rejected")
    }
    try check(try Data(contentsOf: note.appendingPathComponent("document.json")) == originalBytes,
      "rejected commands cannot overwrite a document")

    let file = directory.appendingPathComponent("样本.bib")
    let bytes = Data("native attachment".utf8)
    try bytes.write(to: file)
    board.writeObjects([file as NSURL])
    let asset: JSONValue = .object(["type": .string("kangarooAttachment"), "attrs": .object([
      "href": .string("attachments/source.bib"), "label": .string("来源.bib"), "width": .number(420),
    ])])
    try bytes.write(to: note.appendingPathComponent("attachments/source.bib"))
    func item(_ nodes: [JSONValue], task: Bool = false) -> JSONValue {
      var value: JSONValue = .object(["type": .string(task ? "taskItem" : "listItem"), "content": .array(nodes)])
      if task { value["attrs"] = .object(["id": .string("stable-task"), "checked": .bool(false)]) }
      return value
    }
    func list(_ type: String, _ items: [JSONValue], start: Int = 1) -> JSONValue {
      var value: JSONValue = .object(["type": .string(type), "content": .array(items)])
      if type == "orderedList" { value["attrs"] = .object(["start": .number(Decimal(start))]) }
      return value
    }
    func load(_ nodes: [JSONValue]) {
      session.document = .object(["type": .string("doc"), "content": .array(nodes)])
      session.undo.removeAllActions()
      render()
      window.contentView?.layoutSubtreeIfNeeded()
    }
    let bullet = list("bulletList", [item([.paragraph("项目列表"), asset]), item([.paragraph()])])
    let numbered = list("orderedList", [item([.paragraph("编号第一行")]), item([.paragraph("编号第二行")])], start: 9)
    let task = list("taskList", [item([.paragraph("待办事项")], task: true)])
    var heading = JSONValue.paragraph("写作界面")
    heading["type"] = .string("heading")
    heading["attrs"]["level"] = .number(1)
    load([heading, bullet, numbered, task])
    restoreSelection(EditorSelection(path: [1, 0, 0], range: NSRange(location: 0, length: 0)))
    let chrome = descendant(FormatToolButton.self, in: window.contentView!)
    try check(chrome.count >= 20 && chrome.allSatisfy { button in
      let rail = [todoPaneButton, attachmentPaneButton, pomodoroPaneButton, detailToggleButton]
      let side: CGFloat
      if workspaceHeaderButtons.contains(button) || button === workspaceOpenButton { side = 24 }
      else if button.editorTool != nil || navigationStops.contains(button) || rail.contains(where: { $0 === button }) { side = 28 }
      else { side = 32 }
      return abs(button.bounds.width - side) < 0.5 && abs(button.bounds.height - side) < 0.5
    },
      "header, tab, attachment and format toolbar targets are square (\(chrome.map { $0.bounds.size }))")
    let editingWidth = editorScroll.frame.width
    let windowSize = window.frame.size
    let caret = selection()
    try check(attachmentPane.superview == nil && statusHeight.constant == 0,
      "attachment pane and routine status stay out of the editor viewport")
    attachmentPaneButton?.performClick(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    try check(attachmentPane.isDescendant(of: documentSplit) && editorScroll.frame.width < editingWidth
      && attachmentAddButton?.visibleRect.isEmpty == false, "attachment toggle reveals a usable pane")
    attachmentPaneButton?.performClick(nil)
    navigationCollapseButton?.performClick(nil)
    formatPaneButton?.performClick(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    try check(workspacePane.superview == nil && formatScroll?.isHidden == true
      && editorScroll.frame.width > editingWidth + 150
      && window.frame.size == windowSize
      && selection()?.path == caret?.path && selection()?.range == caret?.range,
      "hiding tools gives the editor space and preserves the caret (window \(window.frame), root \(window.contentView!.frame), split \(documentSplit.frame), pane \(documentSplit.arrangedSubviews.map(\.frame)), width \(editorScroll.frame.width) from \(editingWidth))")
    showSearch()
    try check(workspacePane.isDescendant(of: documentSplit) && !searchSidebar.view.isHidden,
      "search opens the workspace after it was hidden")
    hideSearch()
    formatPaneButton?.performClick(nil)
    updateDocumentStatus("测试保存错误")
    window.contentView?.layoutSubtreeIfNeeded()
    try check(statusHeight.constant == 22 && status.visibleRect.height > 0, "save errors stay visible")
    refreshTitle()
    window.contentView?.layoutSubtreeIfNeeded()
    let lanes = descendant(ListMarkerLane.self, in: blocks)
    try check(lanes.count == 5, "five list marker rows")
    for lane in lanes {
      guard let text = lane.text, let first = text.visualLines().first else { throw BundleFailure("List marker has no first line") }
      let midY = lane.convert(lane.marker.frame, to: nil).midY
      let baseline = text.convert(first.rect, to: nil).midY
      try check(abs(midY - baseline) < 1, "marker centers on first text line (\(text.nodePath), \(midY), \(baseline))")
    }
    let numberedX = lanes.filter { $0.marker is NSTextField }.compactMap { $0.text?.convert(.zero, to: nil).x }
    let bulletAndTaskX = lanes.filter { !($0.marker is NSTextField) }.compactMap { $0.text?.convert(.zero, to: nil).x }
    try check(abs((numberedX.first ?? 0) - (numberedX.last ?? 1)) < 1, "9/10 numbering uses a stable text column")
    try check(abs((bulletAndTaskX.first ?? 0) - (bulletAndTaskX.last ?? 1)) < 1, "bullet and task share a text column")
    let taskButton = lanes.compactMap { $0.marker as? NativeTaskCheckbox }.first
    try check(taskButton?.state == .off, "flat task control begins unchecked")
    taskButton?.performClick(nil)
    try check(taskButton?.state == .on && session.document.node(at: [3, 0])["attrs"]["checked"].bool,
      "flat task control toggles the document task")
    session.undo.undo()
    try check(!session.document.node(at: [3, 0])["attrs"]["checked"].bool,
      "task toggle remains undoable")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-editor-polish.png")

    let beforeBackspace = session.document
    restoreSelection(EditorSelection(path: [1, 1, 0], range: NSRange(location: 0, length: 0)))
    focused?.deleteBackward(nil)
    try check(session.document.node(at: [1]).children.count == 1 && selectedMediaPath == [1, 0, 1],
      "Backspace at an empty bullet after a card removes the empty bullet and selects the card")
    try check(session.document.node(at: [1, 0, 1]) == asset, "Backspace retains card data")
    session.undo.undo()
    try check(session.document == beforeBackspace && focused?.nodePath == [1, 1, 0], "undo restores empty item and caret")
    load([list("bulletList", [item([.paragraph("甲")]), item([.paragraph("乙")])])])
    restoreSelection(EditorSelection(path: [0, 1, 0], range: NSRange(location: 0, length: 0)))
    focused?.deleteBackward(nil)
    try check(focused?.string == "甲乙" && focused?.selectedRange().location == 1,
      "Backspace joins ordinary adjacent items at their text boundary")
    load([list("bulletList", [item([.paragraph()]), item([.paragraph("保留")])])])
    restoreSelection(EditorSelection(path: [0, 0, 0], range: NSRange(location: 0, length: 0)))
    focused?.deleteBackward(nil)
    try check(session.document.children.map(\.type) == ["paragraph", "bulletList"], "Backspace at first empty item removes its marker")

    load([.paragraph("左侧右侧"), asset, .paragraph("下一段")])
    restoreSelection(EditorSelection(path: [2], range: NSRange(location: 0, length: 0)))
    let initialFocus = focused
    let first = textViews.first!
    let insertion = first.convert(first.insertionRect(at: 2)!, to: nil)
    let point = NSPoint(x: insertion.midX, y: insertion.midY)
    try check(editorScroll.updateAssetDrag(board, at: point) == .copy && editorScroll.insertionIndicatorVisible
      && focused === initialFocus, "drag shows a caret without moving editor focus")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-attachment-drop.png")
    let card = mediaViews.first!
    let frame = card.convert(card.bounds, to: nil)
    let above = NSPoint(x: frame.midX, y: frame.maxY - 5)
    let below = NSPoint(x: frame.midX, y: frame.minY + 5)
    try check(assetDropLocation(at: above)?.position == mediaRange(card.path)?.from
      && assetDropLocation(at: below)?.position == mediaRange(card.path)?.to, "different halves of a card select different block boundaries")
    editorScroll.draggingExited(nil)
    try check(!editorScroll.insertionIndicatorVisible, "drag exit clears the guide")
    let beforeDrop = session.document
    try check(dropAssets(board, at: point), "drop accepts the indicated position")
    let firstCard = session.document.children.firstIndex { $0["attrs"]["label"].string == "样本.bib" }
    try check(firstCard == 1 && DocumentModel.plainText(session.document.children).contains("右侧")
      && DocumentModel.plainText([session.document.children[0]]) == "左侧",
      "drop inserts at the indicated text boundary without losing either side")
    session.undo.undo()
    try check(session.document == beforeDrop && focused?.nodePath == [2], "drop undo restores former selection")

    // Drag a tall image into the visible page after scrolling away from the caret.
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 160, pixelsHigh: 1400,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
    board.clearContents()
    board.setData(bitmap.representation(using: .png, properties: [:])!, forType: .png)
    for count in [0, 8] {
      load(Array(repeating: asset, count: count) + (0..<100).map { .paragraph("第\($0)行") })
      restoreSelection(EditorSelection(path: [count], range: NSRange(location: 0, length: 0)))
      let clip = editorScroll.contentView
      let line = textViews[50]
      let fraction: CGFloat = count == 0 ? 0.65 : 0.12
      scrollDocument(to: line.convert(line.bounds, to: clip).minY - clip.bounds.height * fraction)
      let y = clip.bounds.minY
      let hit = line.convert(NSPoint(x: 1, y: line.bounds.midY), to: nil)
      try check(y > 0 && editorScroll.updateAssetDrag(board, at: hit) == .copy
        && clip.bounds.minY == y, "hover keeps the viewport still")
      let existing = mediaViews
      try check(dropAssets(board, at: hit), "drop tall image")
      try check(zip(existing, mediaViews).allSatisfy { $0 === $1 }, "drop keeps mounted cards")
      window.contentView?.layoutSubtreeIfNeeded()
      mediaViews.last?.loadPreviewIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
      try check(abs(clip.bounds.minY - y) < 1 && mediaViews.last?.thumbnailLoaded == true,
        "image drop after \(count) cards keeps the visible page (\(y) → \(clip.bounds.minY))")
      session.undo.undo()
      try check(focused?.nodePath == [count] && mediaViews.count == count, "drop undo restores offscreen caret")
    }
    print("PASS native editor polish: square toolbar controls, list and task geometry, empty-list Backspace, attachment drop guides and undo, nested workspace creation, and no-overwrite validation.")
  }
}

extension NativeApp {
  func chromeMouseChecks() throws {
    guard CGPreflightPostEventAccess(), let originalPointer = CGEvent(source: nil)?.location,
      let primaryScreen = NSScreen.screens.first, let original = current
    else { throw BundleFailure("Mouse check requires macOS Accessibility access") }
    defer { CGWarpMouseCursorPosition(originalPointer) }

    let area = primaryScreen.visibleFrame
    let size = NSSize(width: min(1200, area.width), height: min(800, area.height))
    window.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
      width: size.width, height: size.height), display: true)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))

    try newUntitledDocument()
    guard let draft = current, draft !== original else { throw BundleFailure("Mouse check could not open a second tab") }
    if attachmentPane.superview == nil { toggleAttachmentPane() }
    window.contentView?.layoutSubtreeIfNeeded()

    func gesture(in view: NSView, at point: NSPoint, horizontalDelta: CGFloat = 0) {
      let screenPoint = window.convertPoint(toScreen: view.convert(point, to: nil))
      let start = CGPoint(x: screenPoint.x, y: primaryScreen.frame.maxY - screenPoint.y)
      DispatchQueue.global().async {
        func post(_ type: CGEventType, at point: CGPoint) {
          CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
            mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        post(.mouseMoved, at: start)
        Thread.sleep(forTimeInterval: 0.08)
        post(.leftMouseDown, at: start)
        Thread.sleep(forTimeInterval: 0.09)
        for step in 1...6 where horizontalDelta != 0 {
          post(.leftMouseDragged, at: CGPoint(x: start.x + horizontalDelta * CGFloat(step) / 6, y: start.y))
          Thread.sleep(forTimeInterval: 0.025)
        }
        post(.leftMouseUp, at: CGPoint(x: start.x + horizontalDelta, y: start.y))
      }
      let deadline = Date(timeIntervalSinceNow: 0.65)
      while let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
        NSApp.sendEvent(event)
      }
      window.contentView?.layoutSubtreeIfNeeded()
    }

    func clickTab(_ session: Session) throws {
      guard let button = tabs.arrangedSubviews.compactMap({ $0 as? ThemeTabButton })
        .first(where: { $0.session === session }) else { throw BundleFailure("Tab missing") }
      button.scrollToVisible(button.bounds)
      let point = NSPoint(x: button.bounds.minX + 20, y: button.bounds.midY)
      gesture(in: button, at: point)
    }
    try clickTab(original)
    let originalTabSelected = current === original
    try clickTab(draft)
    let draftSelected = current === draft

    let panes = documentSplit.arrangedSubviews
    guard panes.count == 3 else { throw BundleFailure("Mouse check requires three visible panes") }
    let windowSize = window.frame.size
    func dragDivider(_ index: Int, by delta: CGFloat) {
      let x = panes[index].frame.maxX + documentSplit.dividerThickness / 2
      gesture(in: documentSplit, at: NSPoint(x: x, y: documentSplit.bounds.midY), horizontalDelta: delta)
    }
    let leftWidth = panes[0].frame.width
    let leftDelta: CGFloat = leftWidth > 230 ? -42 : 42
    dragDivider(0, by: leftDelta)
    let leftChange = panes[0].frame.width - leftWidth
    let rightWidth = panes[2].frame.width
    let rightDelta: CGFloat = rightWidth > 230 ? 42 : -42
    dragDivider(1, by: rightDelta)
    let rightChange = panes[2].frame.width - rightWidth

    guard originalTabSelected && draftSelected && abs(leftChange - leftDelta) < 3
      && abs(rightChange + rightDelta) < 3 && window.frame.size == windowSize else {
      throw BundleFailure("Mouse interaction: original tab \(originalTabSelected), draft tab \(draftSelected), workspace change \(leftChange) wanted \(leftDelta), attachment change \(rightChange) wanted \(-rightDelta), window \(window.frame.size) from \(windowSize)")
    }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kangaroo-row-focus-" + UUID().uuidString)
    let folder = directory.appendingPathComponent("222", isDirectory: true)
    let backup = directory.appendingPathComponent("backup", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      closeWorkspace()
      try? FileManager.default.removeItem(at: directory)
    }
    try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
    setWorkspaceRoot(directory)
    func clickFolder(_ url: URL) throws {
      guard let row = workspaceRow(url) else { throw BundleFailure("Workspace folder row missing") }
      gesture(in: row, at: NSPoint(x: 40, y: row.bounds.midY))
      guard let refreshed = workspaceRow(url), window.firstResponder === refreshed,
        refreshed.state == .on, refreshed.focusRingType == .none else {
        throw BundleFailure("Workspace folder focus must use the full-row outline")
      }
    }
    try clickFolder(folder)
    try clickFolder(folder)
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-row-focus-fixed.png")
    try clickFolder(backup)
    guard workspaceRow(folder)?.state == .off && expandedWorkspaceFolders.contains(backup.path) else {
      throw BundleFailure("Workspace folder highlight and expansion must follow the click")
    }
    print("PASS macOS mouse input: document tabs, pane dividers and workspace focus")
  }
}
