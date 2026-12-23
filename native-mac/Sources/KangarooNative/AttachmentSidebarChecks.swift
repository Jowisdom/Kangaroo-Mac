import AppKit
import KangarooCore

extension NativeApp {
  func attachmentSidebarChecks() throws {
    let fm = FileManager.default
    let temporary = fm.temporaryDirectory.appendingPathComponent("kangaroo-attachment-sidebar-\(UUID().uuidString)")
    try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
    let root = temporary.appendingPathComponent("附件测试.kangaroo")
    let originalSessions = sessions, originalIndex = activeIndex, originalCaret = selection()
    let originalAttachmentPane = attachmentPane.superview != nil
    let originalWorkspace = workspace
    let originalErrorHandler = attachmentTrashErrorHandler
    let originalSystemHandler = linkSystemActionHandler
    let board = NSPasteboard.withUniqueName()
    defer {
      board.releaseGlobally()
      attachmentTrashErrorHandler = originalErrorHandler
      linkSystemActionHandler = originalSystemHandler
      workspace = originalWorkspace
      sessions = originalSessions
      activeIndex = originalIndex
      if (attachmentPane.superview != nil) != originalAttachmentPane { toggleAttachmentPane() }
      render()
      restoreSelection(originalCaret)
      try? fm.removeItem(at: temporary)
    }
    func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try condition() else { throw BundleFailure("Attachment sidebar: " + message) }
    }
    let store = try BundleStore.create(at: root)
    let session = Session(store)
    func node(_ path: String, _ label: String) -> JSONValue {
      .object(["type": .string("kangarooAttachment"), "attrs": .object([
        "href": .string(DocumentAssets.encodedPath(path)), "label": .string(label), "id": .string("legacy-shared-id"),
        "width": .number(510), "future": .string("keep"),
      ])])
    }
    let existing = "attachments/报告 #%.txt"
    let missing = "attachments/找不到.txt"
    let image = "attachments/images/private.png"
    let folder = "attachments/资料"
    let bytes = Data([0, 10, 255])
    let tree = AssetTree(files: [existing: bytes, image: Data([0]), folder + "/nested/info.txt": bytes],
      directories: [folder, folder + "/nested", folder + "/nested/empty"])
    try tree.write(into: root)
    var document = JSONValue.emptyDocument
    document["content"] = .array([.paragraph("正文"), node(existing, "第一次引用"),
      node(existing, "第二次引用"), node(missing, "缺失引用"), .paragraph("结束")])
    try store.save(document)
    session.document = document
    sessions = [session]
    activeIndex = 0
    workspace = nil
    if attachmentPane.superview == nil { toggleAttachmentPane() }
    render()
    window.contentView?.layoutSubtreeIfNeeded()
    try check(try newAttachmentPath("找不到.txt", session: session) == "attachments/找不到-01.txt",
      "new files do not replace a missing reference")
    for name in ["", "../outside", ".hidden", "images", "folder/name", "folder\\name"] {
      try check((try? newAttachmentPath(name, session: session)) == nil, "reject unsafe name \(name)")
    }
    let contents = AttachmentSidebarContents(session)
    try check(contents.referenced.map(\.title) == ["第一次引用", "第二次引用"] && contents.missing.map(\.path) == [missing]
      && contents.unreferenced.map(\.path) == [folder], "original groups omit managed image resources and retain each reference")
    let headers = attachments.arrangedSubviews.compactMap { $0 as? NSStackView }.filter {
      $0.identifier?.rawValue == "attachment-section"
    }
    try check(headers.map { $0.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue } }
      == [["文档引用", "2"], ["缺失附件", "1"], ["未引用附件", "1"]],
      "three section headers show their separate counts")
    try check(headers.map { header in
      header.arrangedSubviews.compactMap { ($0 as? NSButton)?.action }
    } == [[], [], [#selector(cleanUnreferencedAttachments)]], "cleanup appears only in the unreferenced section")
    let first = attachmentRows[0], second = attachmentRows[1], missingRow = attachmentRows[2]
    guard let lastTool = enabledFormatButtons.last, let create = attachmentNewFileButton,
      let add = attachmentAddButton, let cleanup = attachmentCleanupButton,
      let rail = rightRail?.buttons.first(where: { !$0.isHidden && $0.isEnabled }) else {
      throw BundleFailure("Missing keyboard targets in the attachment sidebar")
    }
    func key(_ code: UInt16, _ chars: String, to target: NSView, back: Bool = false) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: back ? [.shift] : [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: chars,
        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
      else { throw BundleFailure("Cannot create sidebar keyboard event") }
      window.sendEvent(event)
      try check(window.firstResponder === target, "keyboard target \(target) for key \(code)")
    }
    window.makeFirstResponder(lastTool)
    try key(48, "\t", to: create)
    try key(48, "\t", to: add)
    try key(48, "\t", to: first)
    try key(125, "\u{f701}", to: second)
    try key(119, "\u{f72b}", to: attachmentRows.last!)
    try key(115, "\u{f729}", to: first)
    try key(48, "\t", to: cleanup)
    try key(48, "\t", to: rail)
    for control in [cleanup, first, add, create, lastTool] as [NSButton] {
      try key(48, "\u{19}", to: control, back: true)
    }
    try check(session.document == document && !session.undo.canUndo, "navigating attachments is non-destructive")
    try check(first.attachmentMenu().items.filter { !$0.isSeparatorItem }.map(\.title) ==
      ["预览", "打开", "在访达中显示", "复制", "创建副本", "插入到正文", "重命名", "从正文移除"],
      "referenced attachment menu")
    var opened: URL?
    linkSystemActionHandler = { action in
      if case .open(let url) = action { opened = url }
      return true
    }
    mediaViews.first { $0.path == [1] }?.openButton.performClick(nil)
    try check(opened?.path == root.appendingPathComponent(existing).path,
      "the card's Open button uses the system application")
    first.performClick(nil)
    try check(selectedMediaPath == [1] && first.state == .on && second.state == .off, "click jumps to first reference")
    second.performClick(nil)
    try check(selectedMediaPath == [2] && second.state == .on && first.state == .off, "same file and same legacy ID still jump to their own card")
    missingRow.performClick(nil)
    try check(selectedMediaPath == [3] && missingRow.state == .on && missingRow.attachmentMenu().items.map(\.title) == ["编辑链接…", "从正文移除"],
      "missing attachment can be located even though its file is unavailable")
    missingRow.remove()
    try check(AttachmentSidebarContents(session).missing.isEmpty && fm.fileExists(atPath: root.appendingPathComponent(existing).path), "deleting a reference leaves other files untouched")
    session.undo.undo()
    try check(AttachmentSidebarContents(session).missing.count == 1, "undo restores a deleted missing reference")

    try copyAttachmentFile(first.entry!, session: session, pasteboard: board)
    try check(canPasteAttachmentCopy(from: board) &&
      board.string(forType: .string) == "报告 #%.txt", "sidebar reuses smart copy")
    let clipboardFiles = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    try check(clipboardFiles?.first?.path == root.appendingPathComponent(existing).path,
      "saved attachments still expose the original Finder file URL")
    try duplicateAttachment(existing, session: session, nodePath: [2])
    let copy = "attachments/报告 #%-01.txt"
    let savedCopy = root.appendingPathComponent(copy)
    let newEntry = AttachmentSidebarContents(session).referenced.first { $0.path == copy }
    try check(try Data(contentsOf: savedCopy) == bytes && newEntry != nil, "card duplicate publishes distinct bytes and a new card")
    let newNode = session.document.node(at: newEntry!.nodePath!)
    try check(newNode["attrs"]["id"].string != "legacy-shared-id" && !newNode["attrs"]["identity"].string.isEmpty
      && newNode["attrs"]["future"].string == "keep", "duplicated card preserves attributes and receives a fresh attachment identity")
    var conflicts = 0
    attachmentTrashErrorHandler = { _ in conflicts += 1 }
    try Data([17]).write(to: savedCopy)
    session.undo.undo()
    try check(try conflicts == 1 && Data(contentsOf: savedCopy) == Data([17])
      && AttachmentSidebarContents(session).referenced.count == 3,
      "if the copy was edited outside the app, a failed undo preserves both the file and its card")
    try bytes.write(to: savedCopy)
    session.undo.undo()
    try check(!fm.fileExists(atPath: savedCopy.path) && AttachmentSidebarContents(session).referenced.count == 2, "one undo removes both new file and card")
    session.undo.redo()
    try check(fm.fileExists(atPath: savedCopy.path) && AttachmentSidebarContents(session).referenced.count == 3, "redo restores file and reference")
    try duplicateAttachment(folder, session: session)
    let directoryCopy = root.appendingPathComponent("attachments/资料-01/nested/empty")
    try check(fm.fileExists(atPath: directoryCopy.path) && AttachmentSidebarContents(session).unreferenced.count == 2, "sidebar copy keeps empty descendants and creates no reference")
    session.undo.undo()
    try check(!fm.fileExists(atPath: directoryCopy.path), "folder copy undo removes the entire subtree")

    let orphan = attachmentRows.first { $0.entry?.path == folder }!
    try check(orphan.attachmentMenu().items.last?.title == "移入回收站…", "unused attachment menu")
    orphan.attachmentMenu().performActionForItem(at: orphan.attachmentMenu().indexOfItem(withTitle: "创建副本"))
    let copyDeadline = Date().addingTimeInterval(8)
    while !fm.fileExists(atPath: directoryCopy.path) && Date() < copyDeadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.025))
    }
    try check(fm.fileExists(atPath: directoryCopy.path), "the original sidebar menu action publishes a folder copy")
    session.undo.undo()

    let external = temporary.appendingPathComponent("外部资料.txt")
    try bytes.write(to: external)
    board.clearContents()
    board.writeObjects([external as NSURL])
    let preservedDocument = session.document
    try check(attachmentScroll.onImport?(board) == true, "sidebar drop starts native attachment import")
    let deadline = Date().addingTimeInterval(8)
    while assetImportController != nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.025)) }
    let stored = "attachments/外部资料.txt"
    let storedURL = root.appendingPathComponent(stored)
    try check(try Data(contentsOf: storedURL) == bytes && session.document == preservedDocument
      && attachmentRows.contains(where: { $0.entry?.path == stored && $0.entry?.nodePath == nil }), "sidebar import persists independently of saving the document and leaves body alone")
    session.undo.undo()
    try check(!fm.fileExists(atPath: storedURL.path), "drop undo removes the published file")
    session.undo.redo()
    try check(fm.fileExists(atPath: storedURL.path), "drop redo restores the published file")
    board.clearContents()
    board.setData(try JSONEncoder().encode(SidebarAttachmentDrag(tabID: session.tabID, path: stored)), forType: SidebarAttachmentDrag.type)
    let caret = try DocumentModel.position(in: session.document, path: [0], offset: 1)
    try check(importPasteboardAssets(board, at: caret), "sidebar drag resolves the original path")
    try check(AttachmentSidebarContents(session).referenced.contains { $0.path == stored }
      && !fm.fileExists(atPath: root.appendingPathComponent("attachments/外部资料-01.txt").path),
      "drag into the body adds a reference without copying the file again")
    session.undo.undo()
    var refusedCleanup = false
    do { try trashUnreferencedAttachments([stored, folder], session: session) }
    catch is BundleFailure { refusedCleanup = true }
    try check(refusedCleanup && fm.fileExists(atPath: storedURL.path) && fm.fileExists(atPath: root.appendingPathComponent(folder).path),
      "unresolved attachments prevent batch cleanup")
    attachmentRows.first(where: { $0.entry?.path == missing })?.remove()
    try trashUnreferencedAttachments([stored, folder, existing], session: session)
    try check(!fm.fileExists(atPath: storedURL.path) && !fm.fileExists(atPath: root.appendingPathComponent(folder).path)
      && fm.fileExists(atPath: root.appendingPathComponent(existing).path), "batch clean moves only files still unreferenced to the recycle bin")
    session.undo.undo()
    try check(fm.fileExists(atPath: storedURL.path) && fm.fileExists(atPath: root.appendingPathComponent(folder).path), "one undo restores the cleaned files")
    let firstPath = AttachmentSidebarContents(session).referenced.first!.nodePath!
    try editAttachmentLink(at: firstPath, name: "更名后.txt", reference: DocumentAssets.encodedPath(stored), session: session)
    try check(try Data(contentsOf: root.appendingPathComponent("attachments/更名后.txt")) == bytes
      && session.document.node(at: firstPath)["attrs"]["href"].string == DocumentAssets.encodedPath("attachments/更名后.txt"), "editing card links uses the real safe file rename")
    let renamed = root.appendingPathComponent("attachments/更名后.txt")
    let moved = root.appendingPathComponent("attachments/Finder 外部重命名.txt")
    try fm.moveItem(at: renamed, to: moved)
    refreshAttachmentsFromDisk(session)
    try check(session.document.node(at: firstPath)["attrs"]["href"].string == DocumentAssets.encodedPath("attachments/Finder 外部重命名.txt"),
      "an external same-bundle rename follows the original inode")
    if let card = mediaViews.first(where: { $0.path == firstPath }) {
      card.scrollToVisible(card.bounds)
      showAttachmentLinkEditor(at: firstPath, session: session)
      let form = formatPopover as? ContextLinkDialog
      try check(form?.isShown == true && form?.name.isEditable == true && form?.destination.isEditable == true,
        "the attachment card opens the two-field link dialog")
      formatPopover?.close()
    }
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-attachment-sidebar.png")
    if CommandLine.arguments.contains("--attachment-sidebar-only") {
      let priorTheme = NativeTheme.current.id
      let width = attachmentPane.frame.width
      let divider = documentSplit.arrangedSubviews.count - 2
      defer {
        documentSplit.setPosition(documentSplit.bounds.maxX - width - documentSplit.dividerThickness, ofDividerAt: divider)
        applyTheme(priorTheme, persist: false)
      }
      // A narrower request is clamped by the shared detail pane. Exercise
      // that clamp and verify the count itself stays visible in both themes.
      documentSplit.setPosition(documentSplit.bounds.maxX - 160 - documentSplit.dividerThickness, ofDividerAt: divider)
      for (theme, appearance) in [("dark-ocean", "dark"), ("light-garden", "light")] {
        applyTheme(theme, persist: false)
        window.contentView?.layoutSubtreeIfNeeded()
        let lastHeader = attachments.arrangedSubviews.compactMap { $0 as? NSStackView }.last
        let count = lastHeader?.arrangedSubviews.last
        try check(abs(attachmentPane.frame.width - 236) < 1 && count?.visibleRect.isEmpty == false,
          "section counts stay visible at minimum sidebar width")
        try check(attachmentNewFileButton?.visibleRect.isEmpty == false && attachmentAddButton?.visibleRect.isEmpty == false,
          "new file and import controls remain visible")
        try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-attachment-sidebar-\(appearance).png")
      }

      let empty = try BundleStore.create(at: temporary.appendingPathComponent("空文档.kangaroo"))
      sessions = [Session(empty)]
      render()
      window.contentView?.layoutSubtreeIfNeeded()
      let hint = attachments.arrangedSubviews.first as? NSStackView
      try check(attachmentRows.isEmpty && hint?.arrangedSubviews.count == 2,
        "empty sidebar has a title and the add-or-drop hint")
      try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-attachment-sidebar-empty.png")
      guard let button = attachmentNewFileButton, button.isEnabled, button.image != nil else {
        throw BundleFailure("Missing new attachment button")
      }
      button.performClick(nil)
      guard let editor = attachmentNameEditor, let input = editor.field.currentEditor() as? NSTextView else {
        throw BundleFailure("New attachment did not start filename editing")
      }
      try check(input.string == "未命名.txt" && input.selectedRange() == NSRange(location: 0, length: 3),
        "default filename selects the stem")
      try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-attachment-new.png")
      _ = editor.control(editor.field, textView: input, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
      try check(attachmentNameEditor == nil && attachments.arrangedSubviews.count == 1 && current?.undo.canUndo == false,
        "escape cancels without publishing a file")
      button.performClick(nil)
      window.makeFirstResponder(nil)
      try check(attachmentNameEditor == nil && hint?.isHidden == false && current?.undo.canUndo == false,
        "leaving the filename field cancels a draft file")
      button.performClick(nil)
      attachmentNameEditor?.field.stringValue = "会议 #1.md"
      if let creation = attachmentNameEditor, let text = creation.field.currentEditor() as? NSTextView {
        _ = creation.control(creation.field, textView: text, doCommandBy: #selector(NSResponder.insertNewline(_:)))
      }
      let file = empty.url.appendingPathComponent("attachments/会议 #1.md")
      try check(try Data(contentsOf: file).isEmpty && current?.document == empty.originalDocument
        && attachmentRows.first?.state == .on && attachmentRows.first?.entry?.nodePath == nil,
        "create an empty file without changing the body and select it")
      attachmentRows.first?.openFile()
      try check(opened?.path == file.path, "open the new file in its system editor")
      current?.undo.undo()
      try check(!fm.fileExists(atPath: file.path) && attachmentRows.isEmpty, "undo new file")
      current?.undo.redo()
      try check(fm.fileExists(atPath: file.path) && attachmentRows.count == 1, "redo new file")
      try bytes.write(to: file)
      button.performClick(nil)
      attachmentNameEditor?.field.stringValue = "会议 #1.md"
      attachmentNameEditor?.submit()
      try check(try Data(contentsOf: file) == bytes && attachmentRows.count == 2
        && attachmentRows.contains { $0.entry?.title == "会议 #1-01.md" }, "preserve an existing file")
      let draft = try newUntitledDocument()
      button.performClick(nil)
      attachmentNameEditor?.submit()
      try check(draft.dirty && draft.document == .emptyDocument, "attachment-only draft prompts to save")
      draft.undo.undo()
      try check(!draft.dirty, "undo returns to a clean draft")
      draft.undo.redo()
      let target = temporary.appendingPathComponent("附件草稿.kangaroo")
      try saveSessionAs(draft, to: target)
      try check(!draft.dirty && fm.fileExists(atPath: target.appendingPathComponent("attachments/未命名.txt").path),
        "first save keeps an unreferenced new file")
    }
    try withAutomaticSavingSuspended { try draftAttachmentClipboardChecks(in: temporary, board: board) }
    let previousLanguage = NativeLanguage.current
    defer { NativeLanguage.current = previousLanguage }
    let localized = Session(try BundleStore.create(at: temporary.appendingPathComponent("localized.kangaroo")))
    sessions = [localized]
    activeIndex = 0
    NativeLanguage.current = "en"
    render()
    let empty = attachments.arrangedSubviews.first as? NSStackView
    try check((empty?.arrangedSubviews.first as? NSTextField)?.stringValue == "No attachments",
      "English attachment hint")
    localized.document["content"] = .array([node(missing, "Original title"), .paragraph()])
    try tree.write(into: localized.store.url)
    render()
    let header = attachments.arrangedSubviews.first as? NSStackView
    try check((header?.arrangedSubviews.first as? NSTextField)?.accessibilityLabel() == "Missing attachments, 1 item"
      && attachmentRows.first?.accessibilityLabel() == "Original title, missing attachment"
      && attachmentRows.last?.attachmentMenu().items.last?.title == "Move to Recycle Bin…",
      "English group count, missing file announcement and in-app Recycle Bin action")
    print("PASS native attachment sidebar: reference/missing/orphan sections, repeated links, original-file clipboard, add-only drop, reuse drag, duplicate card/folder, conflict-safe history, cleanup, link editing and external rename.")
  }

  private func draftAttachmentClipboardChecks(in root: URL, board: NSPasteboard) throws {
    let priorPreferences = tabPreferences, priorDrafts = draftRecoveryRoot
    let suite = "KangarooDraftClipboard." + UUID().uuidString
    tabPreferences = UserDefaults(suiteName: suite)!
    draftRecoveryRoot = root.appendingPathComponent("private-drafts")
    defer {
      tabPreferences.removePersistentDomain(forName: suite)
      tabPreferences = priorPreferences
      draftRecoveryRoot = priorDrafts
    }
    let cache = root.appendingPathComponent("clipboard")
    let file = "attachments/草稿 #%.txt", folder = "attachments/资料 #%"
    let bytes = Data([0, 23, 255])
    let tree = AssetTree(files: [file: bytes, folder + "/nested/.hidden": bytes],
      directories: [folder, folder + "/nested", folder + "/nested/empty"])
    let tableBoard = NSPasteboard.withUniqueName()
    defer { tableBoard.releaseGlobally() }

    func verifyPaste(from sourceBoard: NSPasteboard, path: String) throws {
      let destination = root.appendingPathComponent(UUID().uuidString + ".kangaroo")
      let target = Session(try BundleStore.create(at: destination))
      sessions.append(target)
      activeIndex = sessions.count - 1
      render()
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
      let expected = tree.subtree(path)
      guard pasteDocument(from: sourceBoard), target.stagedTree == expected,
        try DocumentAssets.references(in: target.document.children) == [path] else {
        throw BundleFailure("Ordinary paste must stage a complete attachment from a closed draft")
      }
      target.undo.undo()
      try pasteAttachmentCopy(from: sourceBoard, session: target)
      guard try DocumentAssets.references(in: target.document.children) == [path],
        try AssetTree.read(destination.appendingPathComponent(path), as: path) == expected else {
        throw BundleFailure("Paste as copy must publish a complete attachment from a closed draft")
      }
    }

    for path in [file, folder] {
      let draft = try newUntitledDocument()
      let source = draft.store.url
      let expected = tree.subtree(path)
      try publishUnreferencedAttachments([path], tree: expected, session: draft)
      guard let entry = attachmentRows.first(where: { $0.entry?.path == path })?.entry,
        draft.stagedTree == AssetTree(), draft.dirty else {
        throw BundleFailure("Expected a disk-backed, unreferenced draft attachment")
      }
      try copyAttachmentFile(entry, session: draft, pasteboard: board, cacheDirectory: cache)
      if path == file {
        try saveSessionAs(draft, to: root.appendingPathComponent("clipboard-saved.kangaroo"))
      } else {
        guard let card = try clipboardPayload(board)?.slice.content.first else {
          throw BundleFailure("Missing draft attachment card for table clipboard test")
        }
        var table = TableEditing.create(rows: 1, columns: 1)
        table.replace(at: [0, 0, 0], with: card)
        draft.document["content"] = .array([table, .paragraph()])
        render()
        let cell = TableCellSelection(path: [0], rows: 0...0, columns: 0...0)
        restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0), tableCells: cell))
        guard copyTableSelection(to: tableBoard) else { throw BundleFailure("Cannot copy draft table cell") }
        guard try closeSessions([draft], remember: false, decision: { _ in .discard }) else {
          throw BundleFailure("Cannot discard clipboard test draft")
        }
      }
      guard !FileManager.default.fileExists(atPath: source.path),
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
        let copied = urls.first, copied.lastPathComponent == entry.title,
        WorkspaceFiles.contains(copied.resolvingSymlinksInPath(), in: cache.resolvingSymlinksInPath()),
        try AssetTree.read(copied, as: path) == expected else {
        throw BundleFailure("Finder paste must survive draft cleanup with the original names, bytes and empty folders")
      }
      try verifyPaste(from: board, path: path)
      if path == folder { try verifyPaste(from: tableBoard, path: path) }
    }
    print("PASS native draft clipboard: Finder, ordinary paste and paste as copy after first save or discard, including table cells.")
  }
}
