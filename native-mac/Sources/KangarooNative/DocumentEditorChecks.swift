import AppKit
import KangarooCore

extension NativeApp {
  func documentEditorChecks() throws {
    guard let session = current else { throw BundleFailure("No document selection session") }
    let original = session.document
    let pasteboard = NSPasteboard.withUniqueName()
    defer {
      pasteboard.releaseGlobally()
      session.document = original
      session.undo.removeAllActions()
      render()
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Document editor check failed: " + label) }
    }
    var marked = JSONValue.text("中文 😀 Bold")
    marked["marks"] = .array([.object(["type": .string("bold")])])
    let first: JSONValue = .object(["type": .string("paragraph"), "content": .array([marked])])
    let fixture: JSONValue = .object([
      "type": .string("doc"), "metadata": .string("keep"),
      "content": .array([first, .paragraph("middle"), .paragraph("last paragraph")]),
    ])
    session.document = fixture
    session.undo.removeAllActions()
    render()
    let from = try DocumentModel.position(in: fixture, path: [0], offset: 3)
    let to = try DocumentModel.position(in: fixture, path: [2], offset: 4)
    let range = DocumentSelection(anchor: from, head: to)
    applyDocumentSelection(range)
    try check(documentSelection == range, "cross-block selection")
    try check(
      textViews[1].layoutManager?.temporaryAttribute(
        .backgroundColor, atCharacterIndex: 0, effectiveRange: nil) != nil,
      "intermediate block visibly selected")
    try check(copyDocumentSelection(to: pasteboard), "copy custom rich slice")
    try check(
      pasteboard.data(forType: Self.richClipboardType) != nil
        && pasteboard.data(forType: .rtf) != nil, "rich and RTF clipboard formats")
    try check(
      pasteboard.string(forType: .string) == "😀 Bold\nmiddle\nlast",
      "clipboard Unicode and paragraph boundaries")
    try check(copyDocumentSelection(to: pasteboard, cut: true), "cross-block cut")
    let cut = session.document
    try check(
      cut.children.count == 1 && DocumentModel.plainText(cut.children) == "中文  paragraph",
      "cut joins endpoints")
    try check(documentSelection == nil, "cut collapses selection")
    session.undo.undo()
    try check(
      session.document == fixture && documentSelection == range, "undo restores document selection")
    session.undo.redo()
    try check(session.document == cut, "redo cut")
    try check(pasteDocument(from: pasteboard), "paste rich multi-block slice")
    try check(session.document == fixture, "cut/paste preserves exact rich nodes and metadata")
    applyDocumentSelection(range)
    focused!.insertText("替换", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(
      DocumentModel.plainText(session.document.children) == "中文 替换 paragraph",
      "typing replaces cross-block selection")
    try check(documentSelection == nil, "typing collapses selection")
    session.undo.undo()
    try check(session.document == fixture && documentSelection == range, "typing undo selection")

    bold()
    try check(
      session.document.children[1].children.allSatisfy {
        $0["marks"].array.contains { $0.type == "bold" }
      }, "formatting spans paragraph boundaries")
    try check(documentSelection == range, "formatting retains cross-block selection")
    session.undo.undo()
    try check(session.document == fixture, "formatting undo")
    applyDocumentSelection(range)
    focused!.setMarkedText(
      "ni", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(pendingComposition != nil && focused!.hasMarkedText(), "native marked text begins")
    try check(
      !DocumentModel.plainText(session.document.children).contains("ni"),
      "uncommitted candidate is not saved")
    focused!.setMarkedText(
      "nin", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    focused!.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(
      pendingComposition == nil
        && DocumentModel.plainText(session.document.children) == "中文 你 paragraph",
      "composition commits over selection")
    session.undo.undo()
    try check(
      session.document == fixture && documentSelection == range,
      "one undo restores selection before composition")
    restoreSelection(EditorSelection(path: [1], range: NSRange(location: 0, length: 0)))
    focused!.setMarkedText(
      "中文", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    focused!.unmarkText()
    try check(
      pendingComposition == nil
        && session.document.children[1].children[0]["text"].string == "中文middle",
      "unmark commits current composition")
    session.undo.undo()
    try check(session.document == fixture, "unmark undo")
    restoreSelection(EditorSelection(path: [1], range: NSRange(location: 0, length: 0)))
    focused!.setMarkedText(
      "保存", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    window.makeFirstResponder(nil)
    try check(
      pendingComposition == nil
        && session.document.children[1].children[0]["text"].string == "保存middle",
      "focus loss commits composition before save/tab switch")
    session.undo.undo()
    try check(session.document == fixture, "focus commit undo")
    applyDocumentSelection(range)
    focused!.insertLineBreak(nil)
    try check(
      session.document.children.count == 1
        && session.document.children[0].children.contains { $0.type == "hardBreak" },
      "soft line break replaces selection without splitting paragraph")
    session.undo.undo()
    try check(session.document == fixture, "soft line break undo")
    // Exercise the actual tracking loop using queued AppKit mouse events, not only callbacks.
    render()
    window.contentView!.layoutSubtreeIfNeeded()
    let startText = textViews[0]
    let endText = textViews[2]
    let startPoint = startText.convert(NSPoint(x: 2, y: 12), to: nil)
    let endPoint = endText.convert(NSPoint(x: 45, y: 12), to: nil)
    let releaseTime = ProcessInfo.processInfo.systemUptime
    func event(_ type: NSEvent.EventType, at point: NSPoint, time: TimeInterval) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: time,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: type == .leftMouseUp ? 0 : 1)!
    }
    // Place the whole gesture ahead of pending system events, in chronological order.
    NSApp.postEvent(event(.leftMouseUp, at: endPoint, time: releaseTime), atStart: true)
    NSApp.postEvent(event(.leftMouseDragged, at: endPoint, time: releaseTime - 0.01), atStart: true)
    startText.mouseDown(with: event(.leftMouseDown, at: startPoint, time: releaseTime - 0.02))
    try check(pointerGesture == nil, "mouse tracking releases the gesture and its document snapshot")
    try check(
      documentSelection != nil
        && documentSelection!.to > DocumentModel.textBlocks(in: fixture)[2].start,
      "mouse drag reaches another block")
    let preview = window.contentView!
    let bitmap = preview.bitmapImageRepForCachingDisplay(in: preview.bounds)!
    preview.cacheDisplay(in: preview.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "/private/tmp/kangaroo-native-selection.png"))
    focused!.selectAll(nil)
    try check(
      documentSelection?.from == 0 && documentSelection?.to == DocumentModel.contentSize(fixture),
      "Command A selects whole document")
    focused!.deleteBackward(nil)
    try check(
      session.document.children == JSONValue.emptyDocument.children, "delete entire document")
    session.undo.undo()
    try check(session.document == fixture, "all-selection undo")

    restoreSelection(
      EditorSelection(
        path: [0],
        range: NSRange(location: DocumentModel.textBlocks(in: fixture)[0].length, length: 0)))
    focused!.moveRightAndModifySelection(nil)
    try check(
      documentSelection != nil && focused?.nodePath == [1], "Shift Right crosses paragraph boundary"
    )
    focused!.moveLeft(nil)
    try check(documentSelection == nil && focused?.nodePath == [0], "Left collapses selection")

    let rich = NSAttributedString(
      string: "带格式",
      attributes: [
        .font: NSFont.boldSystemFont(ofSize: 16), .underlineStyle: NSUnderlineStyle.single.rawValue,
      ])
    pasteboard.clearContents()
    pasteboard.setData(
      rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:])!,
      forType: .rtf)
    try check(pasteDocument(from: pasteboard), "external RTF paste")
    let runs = session.document.children[0].children
    try check(
      runs.contains {
        $0["text"].string.contains("带格式") && $0["marks"].array.contains { $0.type == "underline" }
      }, "RTF preserves underline")
    let beforeRTFD = session.document, oldFiles = session.stagedAssets
    let combined = NSMutableAttributedString(attributedString: rich)
    let rtfdBytes = Data("RTFD document bytes".utf8)
    let wrapper = FileWrapper(regularFileWithContents: rtfdBytes)
    wrapper.preferredFilename = "测试附件.txt"
    combined.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
    combined.append(NSAttributedString(string: "后半段"))
    pasteboard.clearContents()
    pasteboard.setData(combined.rtfd(from: NSRange(location: 0, length: combined.length),
      documentAttributes: [:])!, forType: .rtfd)
    try check(pasteDocument(from: pasteboard), "external RTFD paste")
    try check(session.document.children.contains { $0.type == "kangarooAttachment" }
      && session.stagedAssets.values.contains(rtfdBytes)
      && DocumentModel.plainText(session.document.children).contains("后半段"), "RTFD text and attachment")
    undoEdit()
    try check(session.document == beforeRTFD && session.stagedAssets == oldFiles, "RTFD atomic undo")
    let tasks: JSONValue = .object([
      "type": .string("taskList"),
      "content": .array(
        ["A", "B"].map { value in
          .object([
            "type": .string("taskItem"),
            "attrs": .object(["id": .string(value), "checked": .bool(false)]),
            "content": .array([.paragraph(value)]),
          ])
        }),
    ])
    session.document = .object(["type": .string("doc"), "content": .array([tasks])])
    session.undo.removeAllActions()
    render()
    let taskFrom = try DocumentModel.position(in: session.document, path: [0, 0, 0], offset: 0)
    let taskTo = try DocumentModel.position(in: session.document, path: [0, 1, 0], offset: 1)
    applyDocumentSelection(DocumentSelection(anchor: taskFrom, head: taskTo))
    try check(copyDocumentSelection(to: pasteboard), "copy task slice")
    restoreSelection(EditorSelection(path: [0, 1, 0], range: NSRange(location: 1, length: 0)))
    try check(pasteDocument(from: pasteboard), "paste task slice")
    let ids = session.document.children[0].children.map { $0["attrs"]["id"].string }
    try check(
      ids.count == 3 && Set(ids).count == 3 && ids[0] == "A" && ids[1] == "B",
      "pasted tasks get new IDs while existing IDs stay intact")
    let movedTasks = session.document
    selectEntireDocument()
    try check(copyDocumentSelection(to: pasteboard, cut: true), "cut complete task list")
    try check(pasteDocument(from: pasteboard), "paste block fragment into empty document")
    try check(session.document == movedTasks, "moving task list retains its IDs")
    // A copied list slice can be fitted into plain text; removed text views cannot
    // send delayed selection/input notifications into the newly rendered document.
    let stale = textViews[0]
    session.document = .object([
      "type": .string("doc"), "content": .array([.paragraph("before after")]),
    ])
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 7, length: 0)))
    try check(pasteDocument(from: pasteboard), "fit list into paragraph")
    try check(
      session.document.children.contains { $0.type == "taskList" }, "paste preserves list container"
    )
    let fitted = session.document
    let fittedSelection = selection()
    textDidChange(Notification(name: NSText.didChangeNotification, object: stale))
    textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: stale))
    try check(
      session.document == fitted && focused !== stale && focused?.nodePath == fittedSelection?.path,
      "stale editor callbacks ignored")
    let heading: JSONValue = .object([
      "type": .string("heading"), "attrs": .object(["level": .number(2)]),
      "content": .array([.text("粘贴标题")]), "future": .string("preserve"),
    ])
    let payload = RichClipboard(
      version: 1, sourceBundle: session.store.url.path,
      slice: DocumentSlice(content: [heading], openStart: 1, openEnd: 1),
      isCut: false, assets: [:])
    pasteboard.clearContents()
    pasteboard.setData(try JSONEncoder().encode(payload), forType: Self.richClipboardType)
    session.document = .emptyDocument
    session.undo.removeAllActions()
    render()
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
    try check(pasteDocument(from: pasteboard), "paste open heading slice")
    let pasted = [heading, JSONValue.paragraph()]
    try check(session.document.children == pasted && textViews.last?.nodePath == [1],
      "paste preserves the defining heading and adds one editable trailing paragraph")
    try check(focused?.nodePath == [0] && focused?.selectedRange() == NSRange(location: 4, length: 0),
      "heading paste leaves the caret at the end of the title")
    session.undo.undo()
    try check(session.document == .emptyDocument, "heading paste undo")
    session.undo.redo()
    try check(session.document.children == pasted, "heading paste redo preserves one trailing paragraph")

    var before = JSONValue.paragraph("one")
    var after = JSONValue.paragraph("two")
    before["future"] = .string("before")
    after["future"] = .string("after")
    let boundaryDoc: JSONValue = .object([
      "type": .string("doc"), "content": .array([before, after, .paragraph("tail")]),
    ])
    session.document = boundaryDoc
    session.undo.removeAllActions()
    render()
    let boundary = DocumentSelection(
      anchor: 1, head: try DocumentModel.position(in: boundaryDoc, path: [1], offset: 0))
    applyDocumentSelection(boundary)
    focused!.deleteBackward(nil)
    try check(
      session.document.children == [after, .paragraph("tail")], "delete complete first block")
    try check(
      focused?.nodePath == [0] && focused?.selectedRange().location == 0, "boundary delete caret")
    session.undo.undo()
    try check(
      session.document == boundaryDoc && documentSelection == boundary,
      "expanded deletion undo selection")
    try pointerSelectionChecks()
    print(
      "PASS native document selection: pointer tracking, cross-block copy/cut/paste, RTF, typing, select-all, keyboard extension, multi-block formatting, marked-text composition, undo selection"
    )
  }
}
