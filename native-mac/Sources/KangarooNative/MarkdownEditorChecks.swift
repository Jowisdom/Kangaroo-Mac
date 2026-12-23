import AppKit
import KangarooCore

extension NativeApp {
  func markdownEditorChecks() throws {
    guard let session = current else { throw BundleFailure("Missing Markdown session") }
    let original = session.document
    let theme = NativeTheme.current.id
    let size = window.frame.size
    let originalSelection = selection()
    defer {
      session.document = original
      session.undo.removeAllActions()
      window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
      applyTheme(theme, persist: false)
      restoreSelection(originalSelection)
    }
    func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
      guard condition() else { throw BundleFailure("Markdown editor: " + label) }
    }
    func load(_ before: String, _ suffix: String = "") {
      var paragraph = JSONValue.paragraph(before + suffix)
      paragraph["futureBlock"] = .string("kept")
      session.document = .object(["type": .string("doc"), "content": .array([paragraph, .paragraph("下一段")])])
      session.undo.removeAllActions()
      render()
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: before.utf16.count, length: 0)))
    }
    func type(_ value: String) {
      focused?.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    load("##", "保留正文")
    let beforeHeading = session.document
    type(" ")
    try check(session.document.children[0].type == "heading" && session.document.children[0]["attrs"]["level"].int == 2,
      "heading shortcut")
    try check(focused?.string == "保留正文" && focused?.selectedRange().location == 0, "heading preserves suffix and caret")
    try check(session.document.children[0]["futureBlock"].string == "kept", "opaque block metadata")
    session.undo.undo()
    try check(session.document == beforeHeading && focused?.selectedRange().location == 2, "one undo restores prefix")
    session.undo.redo()
    try check(session.document.children[0].type == "heading", "redo restores heading")
    load("##")
    type(" ")
    focused?.deleteBackward(nil)
    try check(session.document.children[0].type == "paragraph" && focused?.string == "## ",
      "immediate Backspace keeps the original Markdown literal")

    for (prefix, block) in [("-", "bulletList"), ("7.", "orderedList"), ("[x]", "taskList"), (">", "blockquote")] {
      load(prefix)
      type(" ")
      try check(session.document.children[0].type == block, prefix + " block shortcut")
      try check(focused?.string.isEmpty == true, prefix + " leaves an editable text block")
      type("中文")
      try check(focused?.string == "中文", prefix + " subsequent typing")
    }
    load("--")
    type("-")
    try check(session.document.children.map(\.type) == ["horizontalRule", "paragraph", "paragraph"], "divider keeps a paragraph")
    load("```swift")
    focused?.insertNewline(nil)
    try check(session.document.children[0].type == "codeBlock"
      && session.document.children[0]["attrs"]["language"].string == "swift", "Return completes a code fence")
    type("**内容*"); type("*")
    try check(focused?.string == "**内容**", "code keeps Markdown punctuation literal")
    focused?.insertNewline(nil)
    focused?.insertNewline(nil)
    focused?.insertNewline(nil)
    try check(session.document.children[1].type == "paragraph" && focused?.nodePath == [1]
      && session.document.node(at: [0, 0])["text"].string == "**内容**",
      "third Return leaves the code block without extra blank lines")
    for (prefix, delimiter, mark) in [
      ("**你好 😀*", "*", "bold"), ("_斜体", "_", "italic"), ("~~划掉~", "~", "strike"), ("`code", "`", "code"),
    ] {
      load("前文 " + prefix, " 尾部")
      type(delimiter)
      let runs = session.document.children[0].children
      try check(runs.contains(where: { $0["marks"].array.contains(where: { $0.type == mark }) }), mark + " formatted run")
      try check(focused?.string.hasPrefix("前文 ") == true && focused?.string.hasSuffix(" 尾部") == true,
        mark + " preserves surrounding text")
      type("后")
      let after = session.document.children[0].children
      try check(after.contains(where: { $0["text"].string.contains("后") && $0["marks"].array.isEmpty }),
        mark + " does not style following typing")
    }
    load("\\**字*")
    type("*")
    try check(focused?.string == "\\**字**", "escaped punctuation remains literal")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    load("表格：")
    let previous = session.document
    board.setString("| 名称 | 状态 |\n| --- | :---: |\n| 草稿 | 完成 |", forType: .string)
    try check(pasteDocument(from: board), "Markdown table takes normal paste path")
    let pasted = session.document.children.first(where: { $0.type == "table" })
    try check(pasted?.children.count == 2
      && pasted?.node(at: [1, 1])["attrs"]["align"].string == "center", "table cells and alignment")
    session.undo.undo()
    try check(session.document == previous && focused?.string == "表格：", "table paste undo")
    load("")
    board.clearContents()
    board.setString("普通文字 | **保持字面**", forType: .string)
    try check(pasteDocument(from: board) && focused?.string == "普通文字 | **保持字面**", "ordinary clipboard stays literal")

    let jpeg = "https://www.pbs.org/wnet/nature/files/2021/05/patrick-kalkman-WSG7DwLxX6o-unsplash-scaled.jpeg"
    let syntax = "![art](\(jpeg))"
    // Reproduce the existing two-run paragraph: a plain ! followed by a marked link.
    func loadLinkedImage(_ alt: String) {
      load("")
      let link = DocumentModel.settingMark(.text("[\(alt)](\(jpeg))"), name: "link",
        attributes: .object(["href": .string(jpeg)]))
      var doc = session.document
      doc["content"] = .array([.object(["type": .string("paragraph"), "content": .array([.text("!"), link])]),
        .paragraph("下一段")])
      session.document = doc
      render()
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: DocumentModel.contentSize(doc.children[0]), length: 0)))
    }
    func checkJPEG(_ alt: String, _ label: String) throws {
      let first = session.document.children.first
      try check(first?.type == "image" && first?["attrs"]["src"].string == jpeg
        && first?["attrs"]["alt"].string == alt && mediaViews.first?.isRemote == true
        && focused?.nodePath == [1] && session.document.children.last == .paragraph("下一段"), label)
    }
    for alt in [jpeg, "art"] {
      loadLinkedImage(alt)
      let previous = session.document
      focused?.insertNewline(nil)
      try checkJPEG(alt, "Return on ! followed by an existing link")
      session.undo.undo()
      try check(session.document == previous, "undo restores the original marked link")
    }

    loadLinkedImage("art")
    var mismatched = session.document
    mismatched["content"] = .array([.object(["type": .string("paragraph"), "content": .array([
      .text("!"), DocumentModel.settingMark(.text(String(syntax.dropFirst())), name: "link",
        attributes: .object(["href": .string("https://example.invalid/other.jpeg")]))
    ])])])
    let unsafeEdit = try MarkdownTyping.apply(mismatched, path: [0], offset: syntax.utf16.count, inserting: "\n")
    try check(unsafeEdit == nil, "displayed and marked URLs must agree")

    load("")
    for character in syntax { type(String(character)) }
    try checkJPEG("art", "final parenthesis converts typed image")
    focused?.deleteBackward(nil)
    try check(focused?.string == syntax, "Backspace restores typed source")
    load("")
    type("[art](\(jpeg))")
    try check(session.document.node(at: [0, 0])["marks"].array.first?.type == "link", "ordinary link stays editable")
    focused?.setSelectedRange(NSRange(location: 0, length: 0))
    type("!")
    try checkJPEG("art", "prefix an existing link with !")
    load("![art](", ")")
    board.clearContents()
    board.setString(jpeg, forType: .string)
    try check(pasteDocument(from: board), "paste URL into typed image syntax")
    try checkJPEG("art", "partial paste converts image")
    session.undo.undo()
    try check(focused?.string == "![art]()", "partial paste undoes in one step")
    for alt in ["", "art"] {
      load("!")
      showToolbarLink(formatButtons["link"])
      guard let panel = formatPopover as? ToolbarLinkPanel else { throw BundleFailure("Missing image link panel") }
      panel.label.stringValue = alt
      panel.href.stringValue = jpeg
      panel.submit.performClick(nil)
      try checkJPEG(alt.isEmpty ? jpeg : alt, "link panel completes image")
      session.undo.undo()
      try check(focused?.string == "!", "undo toolbar image insertion")
    }
    load("前文 " + String(syntax.dropLast()))
    type(")")
    try check(focused?.string == "前文 " + syntax && mediaViews.isEmpty, "do not replace surrounding prose")
    load("```md")
    focused?.insertNewline(nil)
    type(syntax)
    try check(focused?.string == syntax && mediaViews.isEmpty, "typed image remains literal in code")
    print("PASS standard JPEG image completion by typing, pasting, toolbar and existing links")

    let address = jpeg
    let image = "![rat](\(address))"
    let captioned = "这是一张图片：\n\n" + image
    let standard = "![art](\(address))"
    for input in [image, captioned, standard] {
      session.document = .emptyDocument
      session.undo.removeAllActions()
      render()
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
      // Exercise the same NSTextView paste action as Cmd-V, using the smoke-test clipboard.
      let clipboard = NSPasteboard.editorClipboard
      clipboard.clearContents()
      clipboard.setString(input, forType: .string)
      if input == standard {
        clipboard.setString("<pre>" + input + "</pre>", forType: .html)
      }
      focused?.paste(nil)
      let expected = input == captioned ? ["paragraph", "image", "paragraph"] : ["image", "paragraph"]
      try check(session.document.children.map(\.type) == expected, "online image structure \(input)")
      guard let card = mediaViews.first else { throw BundleFailure("Missing pasted image") }
      window.contentView!.layoutSubtreeIfNeeded()
      try check(card.isImage && card.isRemote
        && card.node["attrs"]["src"].string == address
        && card.node["attrs"]["alt"].string == (input.hasPrefix("![art]") ? "art" : "rat")
        && (card.openButton.isHidden || session.remoteImageErrors[address] != nil),
        "image source, alt and no manual load button")
      let doc = session.document
      if input == captioned {
        try check(doc.node(at: [0, 0])["text"].string == "这是一张图片：", "preserve caption")
        let exported = try Markdown.render(doc, style: .standalone)
        let reopened = try MarkdownImport.parse(exported)
        try check(reopened.node(at: [1])["attrs"]["src"].string == address, "remote image Markdown round trip")
      }
      if input == standard {
        let exported = try Markdown.render(doc, style: .standalone)
        try check(exported.trimmingCharacters(in: .whitespacesAndNewlines) == standard, "clean image Markdown on export")
        try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-online-image.png")
        // Network is opt-in even in the test driver. All other checks run offline.
        if ProcessInfo.processInfo.environment["KANGAROO_CHECK_PBS_IMAGE"] == "1" {
          let end = Date(timeIntervalSinceNow: 20)
          while !card.thumbnailLoaded && session.remoteImageErrors[address] == nil && Date() < end {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
          }
          try check(mediaViews.first?.imageView.image != nil && mediaViews.first?.thumbnailLoaded == true
            && session.remotePreviews[address] != nil && session.document == doc && session.stagedAssets.isEmpty,
            "remote preview \(card.messageLabel.toolTip ?? "")")
          try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-online-loaded.png")
          print("PASS automatic remote image preview without clicking, session cache, unchanged note")
        }
      }
      session.undo.undo()
      try check(session.document == .emptyDocument, "online image paste undo")
      session.undo.redo()
      try check(session.document == doc, "online image redo")
    }
    let mixedLine = image + " 保留后面的说明"
    load(mixedLine)
    focused?.insertNewline(nil)
    try check(session.document.node(at: [0, 0])["text"].string == mixedLine, "Return preserves trailing text")
    load(standard)
    focused?.insertNewline(nil)
    try check(session.document.children.map(\.type) == ["image", "paragraph", "paragraph"]
      && session.document.node(at: [0])["attrs"]["src"].string == address
      && focused?.nodePath == [1], "typed image on Return")
    focused?.deleteBackward(nil)
    try check(focused?.string == standard, "Backspace restores literal image syntax")
    let nonstandard = [
      #"![art]\(https\://www\.pbs.org/wnet/nature/files/2021/05/rat.jpg)"#,
      #"![art]\(https\://www\.pbs.org/rat.jpg\)"#, #"![art](https\://www\.pbs.org/rat.jpg)"#,
      "![rat]\\([\(address)](\(address)))", "![rat]([\(address)](\(address)))", "![rat]\\(\(address))",
    ]
    for literal in nonstandard {
      let parsed = try MarkdownImport.parse(literal)
      try check(parsed.children == [.paragraph(literal)], "nonstandard image stays literal on import")
      load(literal)
      focused?.insertNewline(nil)
      try check(session.document.node(at: [0, 0])["text"].string == literal && mediaViews.isEmpty,
        "nonstandard image stays literal on Return")
    }
    for literal in nonstandard + ["`" + standard + "`", "![rat](file:///tmp/rat.jpg)",
      "![rat](https://user:pass@example.invalid/a)"] {
      load("")
      board.clearContents()
      board.setString(literal, forType: .string)
      try check(pasteDocument(from: board) && focused?.string == literal && mediaViews.isEmpty, "literal image-like input")
    }
    let fencedImage = try MarkdownImport.parse("```md\n" + standard + "\n```")
    try check(fencedImage.node(at: [0, 0])["text"].string == standard, "fenced image notation remains literal")

    let report = #"""
      # 项目周报示例

      > 用少量符号就能把结构和重点排清楚。

      ## 本周进展

      - **加粗重点**、*斜体说明*、~~删除线~~
      - 行内代码：`npm run build`
      - 任务清单：
        - [x] 完成接口联调
        - [ ] 补充单元测试

      ## 步骤说明

      1. 拉取最新代码
      2. 运行本地预览
      3. 提交合并请求

      ## 对比表格

      | 模块 | 状态 | 备注 |
      | :--- | :---: | ---: |
      | 登录 | 已完成 | 延迟 120ms |
      | 导出 | 进行中 | 支持 CSV |

      ## 代码块

      ```js
      function greet(name) {
        return `Hello, ${name}!`;
      }
      ```
      """#
    let escaped = report.split(separator: "\n").map { row in
      row.replacingOccurrences(of: #"([*~`.])"#, with: #"\\$1"#, options: .regularExpression)
        .replacingOccurrences(of: #"^( *)([#>|-])"#, with: #"$1\\$2"#, options: .regularExpression)
        .replacingOccurrences(of: #"^  "#, with: "&#x20; ", options: .regularExpression)
    }.joined(separator: "\n\n")
    for (index, text) in [report, escaped, report.replacingOccurrences(of: "\n", with: "\r\n")].enumerated() {
      session.document = .emptyDocument
      session.undo.removeAllActions()
      render()
      restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
      board.clearContents()
      board.setString(text, forType: .string)
      if index == 1 {
        board.setString("<pre>highlighted</pre>", forType: .html)
        board.setData(Data(#"{\rtf1 highlighted}"#.utf8), forType: .rtf)
      }
      if index == 2 { selectEntireDocument() }
      try check(pasteDocument(from: board), "paste report \(index)")
      let doc = session.document
      try check(doc.children.map(\.type) == ["heading", "blockquote", "heading", "bulletList",
        "heading", "orderedList", "heading", "table", "heading", "codeBlock", "paragraph"],
        "report \(index) blocks \(doc.children.map(\.type))")
      try check(doc.node(at: [0, 0])["text"].string == "项目周报示例" && doc.node(at: [2])["attrs"]["level"].int == 2,
        "heading levels")
      let marks = doc.node(at: [3, 0, 0]).children.flatMap { $0["marks"].array.map(\.type) }
      try check(marks == ["bold", "italic", "strike"]
        && doc.node(at: [3, 1, 0]).children.last?["marks"].array.first?.type == "code", "inline formatting")
      let tasks = doc.node(at: [3, 2, 1])
      try check(tasks.type == "taskList" && tasks.children.map { $0["attrs"]["checked"].bool } == [true, false]
        && doc.node(at: [5]).children.count == 3, "nested tasks and ordered steps")
      try check(doc.node(at: [7]).children.count == 3
        && doc.node(at: [7, 1]).children.map { $0["attrs"]["align"].string } == ["left", "center", "right"],
        "report table and column alignment")
      try check(doc.node(at: [9])["attrs"]["language"].string == "js"
        && doc.node(at: [9, 0])["text"].string == "function greet(name) {\n  return `Hello, ${name}!`;\n}",
        "verbatim JavaScript and indentation")
      try check(focused?.nodePath == [10], "continue writing after the pasted code fence")
      if index == 1 {
        let previousFrame = window.frame
        window.setContentSize(NSSize(width: 1040, height: 1080))
        window.contentView!.layoutSubtreeIfNeeded()
        restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 0)))
        editorScroll.contentView.scroll(to: .zero)
        editorScroll.reflectScrolledClipView(editorScroll.contentView)
        try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-markdown-paste.png")
        window.setFrame(previousFrame, display: false)
      }
      session.undo.undo()
      try check(session.document == .emptyDocument, "report paste undoes as one edit")
      session.undo.redo()
      try check(session.document == doc, "redo preserves task identity")
    }
    load("```md")
    focused?.insertNewline(nil)
    board.clearContents()
    board.setString(report, forType: .string)
    board.setData(Data(#"{\rtf1 highlighted}"#.utf8), forType: .rtf)
    try check(pasteDocument(from: board) && focused?.string == report, "paste literal Markdown into code")
    load("开头", "结尾")
    board.clearContents()
    board.setString("显示文本", forType: .string)
    board.setString("# 标题\n\n- [x] 待办", forType: .init("text/markdown"))
    try check(pasteDocument(from: board)
      && session.document.children.map(\.type) == ["paragraph", "heading", "taskList", "paragraph", "paragraph"]
      && session.document.node(at: [0, 0])["text"].string == "开头"
      && session.document.node(at: [3, 0])["text"].string == "结尾", "typed Markdown between existing text")
    load("")
    board.clearContents()
    board.setString("\\# 不转换\n普通 **正文**", forType: .string)
    try check(pasteDocument(from: board) && session.document.node(at: [0, 0])["text"].string == "\\# 不转换"
      && focused?.string == "普通 **正文**", "single intentional escape stays literal")

    session.document = try MarkdownImport.parse("""
      # 写作笔记

      把想法写下来。用 **清晰的标题** 和简短的段落整理思路，也可以输入 `Markdown` 快捷语法。

      ## 今天要做

      - [x] 整理工作空间
      - [ ] 写完这一页
      - [ ] 检查链接与附件

      > 写作是把复杂的思路变得容易理解。

      ```swift
      let note = "你好，Kangaroo"
      ```
      """)
    workspaceHeading.stringValue = "工作空间"
    try check(session.document.children[0].type == "heading", "sample opens through the Markdown importer")
    for (id, label) in [("light-garden", "light"), ("dark-ocean", "dark")] {
      applyTheme(id, persist: false)
      window.contentView!.layoutSubtreeIfNeeded()
      let tool = formatButtons["heading"]!
      try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-editor-\(label).png")
      try check(!tool.visibleRect.isEmpty && tool.frame.width == 28,
        "\(label) formatting rail remains usable (tool \(tool.frame), visible \(tool.visibleRect), rail \(formatScroll?.frame ?? .zero), panes \(documentSplit.arrangedSubviews.map(\.frame)))")
      let expectedWidth = (editorScroll.contentView.bounds.width - 40) * navigationLayoutPreferences().editor / 100
      try check(abs(blocks.bounds.width - expectedWidth) <= 1 / window.backingScaleFactor,
        label + " saved document width")
    }
    window.setContentSize(NSSize(width: 860, height: 520))
    window.contentView!.layoutSubtreeIfNeeded()
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-editor-compact.png")
    try check(window.contentView!.bounds.height <= 550
      && !formatButtons["heading"]!.visibleRect.isEmpty && blocks.bounds.width >= 300,
      "compact window \(window.frame.size) (minimum \(window.contentMinSize), body \(blocks.bounds), tool \(formatButtons["heading"]!.visibleRect))")
    print("PASS native Markdown editor: typing shortcuts, Backspace, code exit, mixed Markdown and escaped report paste, Unicode, metadata, undo/redo and themed layout.")
  }

  func editorPageChecks() throws {
    guard let session = current, let root = window.contentView, let toolbar = formatScroll,
      let undo = formatButtons["undo"] else { throw BundleFailure("Missing editor page") }
    let oldPreferences = todoPreferences, suite = "KangarooEditorPage." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let original = session.document, previousTheme = NativeTheme.current.id, size = root.bounds.size
    todoPreferences = defaults
    defer {
      defaults.removePersistentDomain(forName: suite)
      todoPreferences = oldPreferences
      window.setContentSize(size)
      session.document = original
      applyTheme(previousTheme, persist: false)
    }
    func frame(_ v: NSView) -> NSRect {
      let rect = v.convert(v.bounds, to: root)
      return NSRect(x: rect.minX, y: root.bounds.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
    var mismatches = [String: String]()
    func compare(_ actual: CGFloat, _ expected: CGFloat, _ detail: String) {
      // AppKit snaps each displayed edge to the backing pixel grid.
      if abs(actual - expected) > 1 / window.backingScaleFactor + 0.01 {
        mismatches[detail] = "\(detail): \(actual), expected \(expected)"
      }
    }
    for width in [1200.0, 850.0] {
      window.setContentSize(.init(width: width, height: width == 1200 ? 800 : 550))
      for percent in [50.0, 79.2, 94, 100] {
        defaults.set("{\"editorWidth\":\(percent)}", forKey: "codex.layout.settings.v1")
        for length in [1, 90] {
          session.document = .object(["type": .string("doc"),
            "content": .array(Array(repeating: .paragraph("第一段正文"), count: length))])
          for theme in ["dark-ocean", "light-snow"] {
            applyTheme(theme, persist: false)
            root.layoutSubtreeIfNeeded()
            editorScroll.contentView.scroll(to: .zero)
            let scroller = frame(editorScroll), page = frame(editorPage), first = frame(textViews[0])
            let available = scroller.width - 40 - (length > 1 ? 11 : 0)
            let paperWidth = min(available, available * percent / 100)
            compare(frame(toolbar).minY, 40, "format bar top")
            compare(frame(undo).minY, 44, "first button top")
            compare(frame(toolbar).minX, root.bounds.width - 73, "format bar x")
            compare(page.minX, scroller.minX + 20 + (available - paperWidth) / 2, "surface x")
            compare(page.width, paperWidth, "surface width")
            compare(first.minX, page.minX, "paragraph x")
            compare(first.minY, 56, "paragraph y")
            compare(first.width, paperWidth, "paragraph width")
            compare(first.height, 20.796875, "single line")
            if length > 1 {
              compare(frame(textViews[1]).minY - first.maxY, 4, "paragraph spacing")
              compare(frame(textViews[length - 1]).minY - first.minY, CGFloat(length - 1) * (20.796875 + 4), "long document line positions")
              compare(page.maxY - frame(textViews[length - 1]).maxY, 0, "end of page")
            } else {
              compare(page.height, scroller.height - 80, "short page minimum")
            }
          }
        }
      }
    }
    session.document = .object(["type": .string("doc"), "content": .array([.paragraph("A中b文3后🙂")])])
    applyTheme("light-snow", persist: false)
    root.layoutSubtreeIfNeeded()
    let sample = textViews[0]
    guard let layout = sample.layoutManager, let container = sample.textContainer, let storage = sample.textStorage else {
      throw BundleFailure("Missing mixed-script paragraph")
    }
    layout.ensureLayout(for: container)
    for (index, expected) in [(0, "Menlo-Regular"), (1, "PingFangSC-Regular"), (6, "AppleColorEmoji")] {
      if (storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.fontName != expected {
        throw BundleFailure("Unexpected font at mixed-script offset \(index)")
      }
    }
    let start = sample.firstRect(forCharacterRange: .init(location: 0, length: 0), actualRange: nil)
    let end = sample.firstRect(forCharacterRange: .init(location: storage.length, length: 0), actualRange: nil)
    compare(end.minX - start.minX, 3 * 9.6328125 + 4 * 16, "mixed-script caret advance")
    compare(frame(sample).height, 20.796875, "mixed-script single line")
    if !mismatches.isEmpty { throw BundleFailure("Editor page " + mismatches.values.sorted().joined(separator: ", ")) }
    print("PASS native editor page: width preferences, document gutters, short and scrolling pages, light/dark themes and toolbar geometry.")
  }
}
