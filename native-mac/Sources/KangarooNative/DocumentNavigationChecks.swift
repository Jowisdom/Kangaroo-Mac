import AppKit
import KangarooCore

extension NativeApp {
  func documentNavigationChecks() throws {
    guard let session = current else { throw BundleFailure("Missing navigation session") }
    let original = session.document
    defer {
      session.document = original
      session.undo.removeAllActions()
      render()
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Document navigation: " + label) }
    }
    func load(_ nodes: [JSONValue]) {
      session.document = .object(["type": .string("doc"), "content": .array(nodes)])
      session.undo.removeAllActions()
      render()
      window.contentView?.layoutSubtreeIfNeeded()
    }
    func caret(_ path: [Int], _ offset: Int) {
      restoreSelection(EditorSelection(path: path, range: NSRange(location: offset, length: 0)))
    }
    func number(_ value: Int) -> JSONValue { .number(Decimal(value)) }
    func selectionJSON() throws -> JSONValue {
      if let path = selectedMediaPath, let range = mediaRange(path) {
        return .object(["type": .string("node"), "anchor": number(range.from)])
      }
      guard let range = activeDocumentRange() else { throw BundleFailure("Missing directed range") }
      return .object([
        "type": .string("text"), "anchor": number(range.anchor), "head": number(range.head),
      ])
    }
    let commands: [(String, Bool, Bool)] = [
      ("moveToBeginningOfDocument", false, false), ("moveToEndOfDocument", true, false),
      ("moveToBeginningOfDocumentAndModifySelection", false, true),
      ("moveToEndOfDocumentAndModifySelection", true, true),
    ]
    func invoke(_ name: String) {
      switch name {
      case "moveToBeginningOfDocument": focused!.moveToBeginningOfDocument(nil)
      case "moveToEndOfDocument": focused!.moveToEndOfDocument(nil)
      case "moveToBeginningOfDocumentAndModifySelection":
        focused!.moveToBeginningOfDocumentAndModifySelection(nil)
      case "moveToEndOfDocumentAndModifySelection":
        focused!.moveToEndOfDocumentAndModifySelection(nil)
      case "movePageUp": focused!.pageUp(nil)
      case "movePageDown": focused!.pageDown(nil)
      case "movePageUpAndModifySelection": focused!.pageUpAndModifySelection(nil)
      case "movePageDownAndModifySelection": focused!.pageDownAndModifySelection(nil)
      default: break
      }
    }
    load([.paragraph("first"), .paragraph("second word"), .paragraph("第三段😀")])
    caret([0], 5)
    func unit(_ forward: Bool, _ paragraph: Bool) throws {
      try check(focused?.onMoveUnit?(focused!, forward, true, paragraph) == true, "Option movement")
    }
    try unit(true, false)
    try check(documentSelection?.anchor == 6 && focused?.nodePath == [1], "word across boundary")
    try unit(true, false)
    try check(documentSelection?.head == 14, "next word retains first anchor")
    try unit(true, true)
    try check(documentSelection?.head == 19, "extend to paragraph end")
    try unit(false, true)
    try check(documentSelection?.head == 8, "shrink to paragraph start")
    try unit(false, false)
    try check(documentSelection == nil && focused?.nodePath == [0], "collapse at original anchor")
    let media: JSONValue = .object([
      "type": .string("kangarooAttachment"),
      "attrs": .object([
        "href": .string("attachments/missing.bin"), "label": .string("附件"),
      ]),
    ])
    let text = "中文 😀 abcdefghijklmnop"
    let nested: JSONValue = .object([
      "type": .string("blockquote"),
      "content": .array([
        .object([
          "type": .string("bulletList"),
          "content": .array([
            .object(["type": .string("listItem"), "content": .array([.paragraph(text)])])
          ]),
        ])
      ]),
    ])
    let table = TableEditing.create(rows: 2, columns: 2)
    var records: [JSONValue] = []
    for nodes in [
      [.paragraph(text), .paragraph("中间"), .paragraph(text)],
      [nested, .paragraph(text), nested, .paragraph()],
      [table, .paragraph(text), table, .paragraph()],
      [media, .paragraph(text), media, .paragraph()], [media, media],
    ] {
      load(nodes)
      let blocks = DocumentModel.textBlocks(in: session.document)
      if let first = blocks.first, let last = blocks.last {
        var inputs = [
          DocumentSelection(anchor: first.start, head: first.start),
          DocumentSelection(anchor: first.start, head: last.start + last.length),
          DocumentSelection(anchor: last.start + last.length, head: first.start),
          DocumentSelection(anchor: last.start + last.length, head: last.start + last.length),
        ]
        if nodes.first?.type == "table" { inputs = [inputs[0], inputs[3]] }
        for input in inputs {
          for (name, _, _) in commands {
            applyDocumentSelection(input)
            let before = try selectionJSON()
            invoke(name)
            records.append(
              .object([
                "doc": session.document, "selection": before,
                "command": .string(name), "native": try selectionJSON(),
              ]))
          }
        }
      }
      for card in mediaViews {
        for (_, forward, extending) in commands {
          selectMedia(card.path)
          _ = try selectionJSON()
          let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero,
            modifierFlags: extending ? [.command, .shift] : [.command], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: forward ? 125 : 126)!
          card.keyDown(with: event)
          _ = try selectionJSON()
        }
      }
      try check(!session.undo.canUndo, "boundary navigation adds no undo entry")
    }

    load((0..<80).map { _ in .paragraph("01234567890123456789") })
    let longDocument = session.document
    for forward in [false, true] {
      for extending in [false, true] {
        caret([30], 7)
        let initial = activeDocumentRange()!
        let characters = String(UnicodeScalar(forward ? 0xF701 : 0xF700)!)
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero,
          modifierFlags: extending ? [.command, .shift] : [.command], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: forward ? 125 : 126)!
        focused!.interpretKeyEvents([event])
        let end = forward ? DocumentModel.contentSize(session.document) - 1 : 1
        try check(
          activeDocumentRange()
            == DocumentSelection(anchor: extending ? initial.anchor : end, head: end),
          "actual AppKit Command-arrow binding across paragraphs")
      }
    }
    let lines = textViews.map {
      $0.convert($0.visualLines()[0].rect, to: editorScroll.documentView)
    }
    let step = lines[1].midY - lines[0].midY
    let height = window.contentView!.bounds.height
    let pageCommands = [
      "movePageUp", "movePageDown", "movePageUpAndModifySelection",
      "movePageDownAndModifySelection",
    ]
    for offsets in [
      [30, 7, 30, 7], [31, 7, 31, 7], [48, 7, 48, 7], [30, 7, 34, 12], [34, 12, 30, 7], [0, 0, 0, 0], [79, 20, 79, 20],
    ] {
      let anchor = try DocumentModel.position(
        in: session.document, path: [offsets[0]], offset: offsets[1])
      let head = try DocumentModel.position(
        in: session.document, path: [offsets[2]], offset: offsets[3])
      for name in pageCommands {
        applyDocumentSelection(DocumentSelection(anchor: anchor, head: head))
        let before = try selectionJSON()
        invoke(name)
        records.append(
          .object([
            "doc": session.document, "selection": before,
            "command": .string(name), "native": try selectionJSON(),
            "lineStep": .number(Decimal(Double(step))),
            "viewportHeight": .number(Decimal(Double(height))),
          ]))
      }
    }
    caret([30], 7)
    let selected = selection()
    let range = activeDocumentRange()
    // Place the viewport away from both edges so the down/up pair is reversible
    // even with the compact v3 paragraph line height.
    scrollDocument(to: editorScroll.contentView.bounds.height / 3)
    let scroll = editorScroll.contentView.bounds.minY
    focused!.scrollPageDown(nil)
    try check(
      editorScroll.contentView.bounds.minY > scroll && activeDocumentRange() == range,
      "Page Down scrolls outer document and preserves caret")
    focused!.scrollPageUp(nil)
    try check(
      abs(editorScroll.contentView.bounds.minY - scroll) < 1 && activeDocumentRange() == range,
      "Page Up reverses scrolling without moving caret")
    focused!.scrollToEndOfDocument(nil)
    try check(
      editorScroll.contentView.bounds.maxY >= editorScroll.documentView!.bounds.height - 1,
      "End scrolls to document bottom")
    focused!.scrollToBeginningOfDocument(nil)
    try check(
      editorScroll.contentView.bounds.minY == 0 && activeDocumentRange() == range,
      "Home scrolls to document top without moving selection")
    restoreSelection(selected)
    focused!.moveToBeginningOfDocumentAndModifySelection(nil)
    let extended = documentSelection
    focused!.insertText("替换", replacementRange: NSRange(location: NSNotFound, length: 0))
    session.undo.undo()
    try check(
      session.document == longDocument && documentSelection == extended,
      "boundary selection typing and undo restore complete range")
    caret([30], 7)
    let beforeIME = session.document
    focused!.setMarkedText(
      "ni", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(
      !navigateDocument(.boundary(forward: false, extending: false)),
      "document movement defers during composition")
    focused!.cancelOperation(nil)
    try check(session.document == beforeIME, "composition cancellation retains original text")
    let codeText = Array(repeating: String(repeating: "a", count: 100), count: 100).joined(
      separator: "\n")
    load([.object(["type": .string("codeBlock"), "content": .array([.text(codeText)])])])
    caret([0], 10 * 101 + 80)
    focused!.pageDown(nil)
    try check(
      focused?.nodePath == [0] && focused!.selectedRange().location % 101 == 80,
      "page movement preserves horizontally scrolled code column")
    focused!.pageUp(nil)
    try check(
      focused!.selectedRange().location == 10 * 101 + 80,
      "reverse code page returns to same column and line")
    load([.paragraph(String(repeating: "中文 👩🏽‍💻 English wrapping text ", count: 200))])
    caret([0], 0)
    focused!.pageDownAndModifySelection(nil)
    try check(
      documentSelection != nil && documentSelection!.head > 1,
      "page selection follows wrapped Unicode text")
    let offset = focused!.selectedRange().location
    try check(
      (focused!.string as NSString).rangeOfComposedCharacterSequence(at: offset).location == offset,
      "page destination does not split an emoji sequence")
    try check(!session.undo.canUndo, "page navigation adds no content undo")
    try mediaScreenshot(
      window.contentView!, path: "/private/tmp/kangaroo-native-document-navigation.png")
    let output =
      ProcessInfo.processInfo.environment["KANGAROO_NATIVE_DOCUMENT_NAVIGATION_FIXTURE"]
      ?? "/private/tmp/kangaroo-native-document-navigation.json"
    try JSONEncoder().encode(records).write(to: URL(fileURLWithPath: output))
    print(
      "PASS native document navigation: boundary commands, directed ranges, page movement/scrolling, media key events, IME and undo. \(records.count) oracle cases."
    )
  }
}
