import AppKit
import KangarooCore

private final class SearchMarkedEditor: NSTextView {
  override func hasMarkedText() -> Bool { true }
}

extension NativeApp {
  func searchEditorChecks() throws {
    try searchIndexPreferenceChecks()
    if ProcessInfo.processInfo.environment["KANGAROO_NATIVE_SEARCH_STRESS"] == "1" {
      try workspaceSearchStressChecks()
    }
    let previous = sessions
    let previousIndex = activeIndex
    let previousWorkspace = workspace
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-search-" + UUID().uuidString)
    let first = try BundleStore.create(at: root.appendingPathComponent("第一份.kangaroo"))
    let second = try BundleStore.create(at: root.appendingPathComponent("资料/第二份.kangaroo"))
    func heading(_ value: String) -> JSONValue {
      .object([
        "type": .string("heading"), "attrs": .object(["level": .number(1)]),
        "content": .array([.text(value)]),
      ])
    }
    var doc = try JSONDecoder().decode(
      JSONValue.self,
      from: Data(
        #"""
        {"type":"doc","content":[
          {"type":"heading","attrs":{"level":1},"content":[{"type":"text","text":"编辑器搜索"}]},
          {"type":"paragraph","content":[{"type":"text","text":"😀 中文检索 Cafe résumé"}]},
          {"type":"taskList","content":[{"type":"taskItem","attrs":{"checked":false,"id":"search-task"},"content":[
            {"type":"paragraph","content":[{"type":"text","text":"安排事项"}]},
            {"type":"taskList","content":[{"type":"taskItem","attrs":{"checked":false,"id":"search-child"},"content":[{"type":"paragraph","content":[{"type":"text","text":"子任务旅行"}]}]}]}
          ]}]},
          {"type":"kangarooAttachment","attrs":{"href":"attachments/预算.pdf","label":"预算附件"}}
        ]}
        """#.utf8))
    try first.save(doc)
    try Data([0, 1, 2]).write(to: first.url.appendingPathComponent("attachments/预算.pdf"))
    try second.save(
      .object(["type": .string("doc"), "content": .array([.paragraph("日程报告"), heading("重庆银行")])]))
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("损坏.kangaroo"), withIntermediateDirectories: true)
    let deleted = try BundleStore.create(at: root.appendingPathComponent("回收站/deleted.kangaroo"))
    try deleted.save(.object(["type": .string("doc"), "content": .array([.paragraph("回收站专属文字")])]))
    let legacy = root.appendingPathComponent("旧笔记.kangaroo")
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    let markdown = legacy.appendingPathComponent("text.markdown")
    try Data("# 旧笔记\n\n投影检索样本".utf8).write(to: markdown)
    let snapshot = try BundleDestination.inspect(root)
    sessions = [Session(first)]
    activeIndex = 0
    workspace = root
    doc["content"] = .array(doc.children + [.paragraph("未保存火星记录")])
    current!.document = doc
    render()
    restoreSelection(EditorSelection(path: [0], range: .init(location: 0, length: 0)))
    showSearch()
    defer {
      hideSearch()
      sessions = previous
      activeIndex = previousIndex
      workspace = previousWorkspace
      searchSidebar.input.stringValue = ""
      searchSidebar.results = []
      searchSidebar.table.reloadData()
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Search editor: " + label) }
    }
    guard let history = current?.undo, let field = activeFieldEditor else {
      throw BundleFailure("Missing search field editor or document undo manager")
    }
    var touchedDocument = false
    history.beginUndoGrouping()
    history.registerUndo(withTarget: self) { _ in touchedDocument = true }
    history.endUndoGrouping()
    try check(history.canUndo && !validateMenuItem(NSMenuItem(title: "", action: #selector(undoEdit), keyEquivalent: "")),
      "empty search history does not expose document undo")
    undoEdit()
    redoEdit()
    try check(!touchedDocument && history.canUndo && current?.document == doc,
      "search undo/redo never consumes document history")
    history.removeAllActions()
    field.insertText("搜索", replacementRange: field.selectedRange())
    if field.allowsUndo && field.undoManager?.canUndo == true {
      undoEdit()
      try check(field.string.isEmpty, "undo only changes the query")
      redoEdit()
      try check(field.string == "搜索", "redo restores the query")
    }
    let priorTheme = NativeTheme.current.id
    searchSidebar.input.stringValue = "预算附件"
    let range = NSRange(location: 1, length: 2)
    searchSidebar.input.currentEditor()?.selectedRange = range
    applyTheme(priorTheme == "light-snow" ? "dark-ocean" : "light-snow", persist: false)
    try check(searchSidebar.input.currentEditor()?.selectedRange == range &&
      searchSidebar.input.stringValue == "预算附件" &&
      !validateMenuItem(NSMenuItem(title: "", action: #selector(bold), keyEquivalent: "")),
      "switching themes preserves the search selection without enabling editor commands")
    applyTheme(priorTheme, persist: false)
    func search(_ query: String, workspace: Bool = true) throws {
      searchSidebar.input.stringValue = query
      searchSidebar.workspaceScope = workspace
      searchSidebar.schedule(immediate: true)
      let deadline = Date().addingTimeInterval(10)
      while searchSidebar.searching && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
      }
      try check(!searchSidebar.searching, "background search completes")
    }
    try search("回收站专属文字")
    try check(searchSidebar.results.isEmpty, "workspace search excludes recycled documents")
    try search("火星")
    try check(
      searchSidebar.results.contains {
        $0.url.path == first.url.path && $0.entry.text == "未保存火星记录"
      }, "unsaved content overrides disk")
    try check(
      searchSidebar.summary.stringValue.contains("1 个文档未能读取"), "unreadable document reported")
    try search("投影检索样本")
    guard let oldHit = searchSidebar.results.first, oldHit.url.path == legacy.path, oldHit.markdownHash != nil else {
      throw BundleFailure("Search editor: Markdown-only bundle missing")
    }
    try search("yinhang")
    let bankHits = searchSidebar.results.filter { $0.url.path == second.url.path }
    try check(bankHits.count == 1 && bankHits.first?.entry.kind == "title"
      && bankHits.first?.entry.path == [1], "pinyin result merges the title with its source heading")
    jumpToSearchResult(bankHits[0])
    try check(
      current?.store.url.path == second.url.path && focused?.string == "重庆银行",
      "opens matching document")
    try check(
      focused?.selectedRange() == NSRange(location: 2, length: 2),
      "pinyin selection maps to original Chinese")
    try search("火星", workspace: false)
    try check(searchSidebar.results.isEmpty, "document scope excludes other documents")
    activeIndex = 0
    render()
    try search("中文", workspace: false)
    jumpToSearchResult(searchSidebar.results.first { $0.entry.kind == "text" }!)
    try check(focused?.selectedRange() == NSRange(location: 3, length: 2), "emoji UTF-16 offset")
    try search("旅行", workspace: false)
    try check(
      searchSidebar.results.contains { $0.entry.kind == "task" && $0.entry.text == "子任务旅行" },
      "nested task searchable")
    try search("预算", workspace: false)
    let attachment = searchSidebar.results.first { $0.entry.kind == "attachment" }!
    jumpToSearchResult(attachment)
    try check(selectedMediaPath == [3], "attachment result selects native card")
    try search("resume", workspace: false)
    try check(searchSidebar.results.contains { $0.entry.text.contains("résumé") }, "accent folding")
    searchSidebar.input.stringValue = "火星"
    searchSidebar.queryChanged()
    searchSidebar.input.stringValue = "银行"
    searchSidebar.workspaceScope = true
    searchSidebar.schedule(immediate: true)
    let deadline = Date().addingTimeInterval(10)
    while searchSidebar.searching && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    try check(
      searchSidebar.results.allSatisfy { !$0.entry.text.contains("火星") },
      "obsolete request cannot overwrite new results")
    try check(try BundleDestination.inspect(root) == snapshot, "search never writes disk")
    try check(sessions[0].dirty && sessions[0].document == doc, "search preserves pending edits")
    window.contentView?.layoutSubtreeIfNeeded()
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-search.png")
    window.makeFirstResponder(searchSidebar.input)
    let fieldEditor = searchSidebar.input.currentEditor() as! NSTextView
    let composing = SearchMarkedEditor(frame: .zero)
    for selector in [#selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
      #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))] {
      searchSidebar.pendingActivation = true
      try check(!searchSidebar.control(searchSidebar.input, textView: composing, doCommandBy: selector)
        && !searchSidebar.pendingActivation && searchSidebar.table.selectedRow == 0 && !searchSidebar.view.isHidden,
        "IME owns candidate commands and cancels pending activation")
    }
    _ = searchSidebar.control(searchSidebar.input, textView: fieldEditor, doCommandBy: #selector(NSResponder.moveUp(_:)))
    try check(searchSidebar.table.selectedRow == searchSidebar.results.count - 1, "Up wraps result selection")
    _ = searchSidebar.control(searchSidebar.input, textView: fieldEditor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    try check(current?.store.url.path == second.url.path, "Enter opens selected result")
    try check(current?.searchQuery == "银行", "query carried to opened tab")
    _ = searchSidebar.control(searchSidebar.input, textView: fieldEditor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
    try check(searchSidebar.view.isHidden && workspaceScroll?.isHidden == false, "Escape restores file tree")
    try check(searchSidebar.results.isEmpty, "hidden sidebar releases its search results")
    showSearch()
    searchSidebar.input.stringValue = "投影检索样本"
    jumpToSearchResult(oldHit)
    let count = sessions.count
    try check(current?.store.url.path != legacy.path && focused?.string == "投影检索样本"
      && focused?.selectedRange().length == 6, "Markdown-only result opens import and selects text")
    jumpToSearchResult(oldHit)
    try check(sessions.count == count, "reuse the matching open copy")
    try check(try Data(contentsOf: markdown) == Data("# 旧笔记\n\n投影检索样本".utf8), "original Markdown unchanged")
    let extra = try BundleStore.create(at: root.appendingPathComponent("外部修改.kangaroo"))
    try extra.save(.object(["type": .string("doc"), "content": .array([.paragraph("初始词条")])]))
    try search("初始词条")
    try check(!searchSidebar.results.isEmpty, "index populated")
    try extra.save(.object(["type": .string("doc"), "content": .array([.paragraph("更新词条")])]))
    let watchDeadline = Date().addingTimeInterval(5)
    while (!searchSidebar.results.isEmpty || searchSidebar.searching) && Date() < watchDeadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    try check(searchSidebar.results.isEmpty && !searchSidebar.searching, "workspace event refreshes visible search")
    try search("更新词条")
    try check(searchSidebar.results.first?.url.path == extra.url.path, "external change invalidates cache")
    let draft = try Session.untitled()
    draft.document["content"] = .array([.paragraph("草稿中的蝴蝶")])
    sessions.append(draft)
    try search("蝴蝶", workspace: false)
    try check(searchSidebar.results.isEmpty, "current document excludes background drafts")
    try search("蝴蝶")
    guard let draftHit = searchSidebar.results.first else {
      throw BundleFailure("Search editor: missing inactive untitled draft")
    }
    try check(draftHit.displayName == draft.title, "draft name matches its tab")
    jumpToSearchResult(draftHit)
    try check(current === draft && focused?.selectedRange() == NSRange(location: 4, length: 2),
      "workspace result selects unsaved text in the original draft tab")
    try check(draft.isUntitled && draft.dirty, "draft activation does not save")
    draft.document = try JSONDecoder().decode(JSONValue.self, from: Data(
      #"""
      {"type":"doc","content":[
        {"type":"heading","attrs":{"level":2},"content":[
          {"type":"text","text":"📎 "},
          {"type":"text","text":"年","marks":[{"type":"link","attrs":{"href":"attachments/采购.pdf"}}]},
          {"type":"text","text":"报","marks":[{"type":"bold"},{"type":"link","attrs":{"href":"attachments/采购.pdf"}}]}
        ]},
        {"type":"taskList","content":[{"type":"taskItem","attrs":{"checked":false,"id":"link"},"content":[
          {"type":"paragraph","content":[{"type":"text","text":"核对"},
            {"type":"text","text":"清单","marks":[{"type":"link","attrs":{"href":"attachments/采购明细.pdf"}}]}]}
        ]}]}
      ]}
      """#.utf8))
    render()
    try search("采购", workspace: false)
    let links = searchSidebar.results
    try check(links.count == 2 && links.allSatisfy { $0.entry.kind == "attachment" },
      "one hit per marked attachment, including headings and tasks")
    for hit in links {
      jumpToSearchResult(hit)
      let first = hit.entry.path.first == 0
      try check(focused?.nodePath == (first ? [0] : [1, 0, 0])
        && focused?.selectedRange() == NSRange(location: first ? 3 : 2, length: 2),
        "file name match selects the linked text, including mixed formatting")
    }
    let many = Array(repeating: JSONValue.paragraph("花园"), count: 235)
    draft.document["content"] = .array(many + [heading("花园")])
    render()
    try search("花园", workspace: false)
    try check(searchSidebar.results.count == 80 && searchSidebar.summary.stringValue.contains("前 80")
      && searchSidebar.results.first(where: { $0.entry.kind == "heading" })?.entry.path == [235],
      "rank all rows and disclose truncation within one long document")
    window.makeFirstResponder(searchSidebar.input)
    let activeEditor = searchSidebar.input.currentEditor() as! NSTextView
    searchSidebar.input.stringValue = "银行"
    searchSidebar.workspaceScope = true
    searchSidebar.queryChanged()
    _ = searchSidebar.control(searchSidebar.input, textView: activeEditor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    hideSearch()
    showSearch()
    try search("银行")
    try check(current === draft && !searchSidebar.pendingActivation, "dismissal cancels pending Return")
    // Collapse during monitor startup, then let queued work and the normal
    // typing debounce expire before restoring the same search page.
    try search("银行", workspace: false)
    searchSidebar.workspaceScope = true
    searchSidebar.schedule(immediate: true)
    let interrupted = searchSidebar.request
    searchSidebar.pendingActivation = true
    documentSplit.hideWorkspace()
    documentSplit.layoutPanes()
    searchSidebar.documentChanged()
    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
    try check(interrupted?.cancelled == true && !searchSidebar.searching
      && searchSidebar.request == nil && searchSidebar.timer == nil && searchSidebar.results.isEmpty
      && !searchSidebar.pendingActivation && current === draft,
      "detached sidebar stops work and cannot reactivate an old hit")
    showWorkspacePane()
    let resumeDeadline = Date().addingTimeInterval(10)
    while searchSidebar.searching && Date() < resumeDeadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    try check(searchSidebar.input.stringValue == "银行" && current === draft
      && searchSidebar.results.contains { $0.url.path == second.url.path },
      "reattaching the sidebar resumes the preserved query")
    let directURL = root.appendingPathComponent("独立文件.md")
    let diskText = "磁盘版本"
    try Data(diskText.utf8).write(to: directURL)
    try search(diskText)
    try check(searchSidebar.results.count == 1 && searchSidebar.results.first?.url.path == directURL.path
      && searchSidebar.results.first?.documentHash == BundleStore.hash(Data(diskText.utf8)),
      "unopened Markdown is searchable while local indexing is disabled")
    let direct = try Session(BundleStore.openMarkdown(directURL))
    direct.document["content"] = .array([.paragraph("独立标签中的星云")])
    sessions.append(direct)
    try search(diskText)
    try check(searchSidebar.results.isEmpty, "open Markdown shadows its saved text")
    try search("星云")
    guard let directHit = searchSidebar.results.first else {
      throw BundleFailure("Search editor: missing active Markdown session")
    }
    direct.document["content"] = .array([heading("独立标签中的星云")])
    jumpToSearchResult(directHit)
    try check(current === draft, "an obsolete hit cannot switch tabs")
    try search("星云")
    guard let updatedHit = searchSidebar.results.first else {
      throw BundleFailure("Search editor: missing updated Markdown session")
    }
    jumpToSearchResult(updatedHit)
    try check(current === direct && focused?.selectedRange() == NSRange(location: 6, length: 2),
      "opened Markdown uses live text")
    try check(try String(contentsOf: directURL, encoding: .utf8) == diskText, "Markdown unchanged by search")
    direct.document["content"] = .array([.paragraph("独立标签已改成萤火")])
    render()
    try search("星云")
    try check(searchSidebar.results.isEmpty, "live index follows tab revisions")
    let freshURL = root.appendingPathComponent("跳转.markdown")
    try Data("# 笔记\n\n检查独立跳转".utf8).write(to: freshURL)
    try search("独立跳转")
    guard let fresh = searchSidebar.results.first else { throw BundleFailure("Search editor: Markdown jump missing") }
    jumpToSearchResult(fresh)
    try check(current?.store.url.path == freshURL.path && focused?.selectedRange() == NSRange(location: 2, length: 4),
      "unopened Markdown jumps to the matching range")
    let changedURL = root.appendingPathComponent("改写.md")
    try Data("# 前一版\n\n前文定位内容".utf8).write(to: changedURL)
    try search("定位内容")
    guard let changed = searchSidebar.results.first else { throw BundleFailure("Search editor: stale Markdown hit missing") }
    try Data("# 新一版\n\n这段已经变化".utf8).write(to: changedURL, options: .atomic)
    jumpToSearchResult(changed)
    try check(current?.store.url.path == changedURL.path && focused?.selectedRange() != NSRange(location: 2, length: 4)
      && current?.store.searchDocumentHash != changed.documentHash,
      "an externally replaced Markdown file cannot receive a stale selection")
    activateSession(direct)

    // Foundation can apply skipDescendants() on a symlink to the next real
    // folder. Cover the three independent scans with the same nested fixture.
    do {
      let folder = root.appendingPathComponent(WorkspaceFiles.diary, isDirectory: true)
      let hidden = folder.appendingPathComponent("私有草稿", isDirectory: true)
      let originalDrafts = draftRecoveryRoot
      draftRecoveryRoot = hidden
      let todos = WorkspaceTodoIndex()
      todos.owner = self
      defer { todos.stop(); draftRecoveryRoot = originalDrafts }
      let day = "2026-08-09"
      var expected = Set<String>()
      for i in 0...5 {
        let parent = i == 5 ? hidden : folder.appendingPathComponent("\(i)-B")
        let url = parent.appendingPathComponent("\(day)日记 \(i).kangaroo")
        let item = try BundleStore.create(at: url)
        var content = doc
        content["content"] = .array([doc.children[2], .paragraph("夹层遍历测试")])
        try item.save(content)
        if i < 5 { expected.insert(item.url.path) }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("\(i)-A"),
          withDestinationURL: deleted.url.appendingPathComponent("document.json"))
      }
      try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("\(day)日记 别名.kangaroo"),
        withDestinationURL: deleted.url)
      try search("夹层遍历测试")
      try check(Set(searchSidebar.results.map { $0.url.path }) == expected,
        "search traverses all real siblings of symlinks and excludes private drafts")
      let diaries = try calendarDiaries(for: day, in: root)
      try check(Set(diaries.map(\.path)) == expected, "daily note discovery keeps real siblings only")
      todos.use(root)
      let deadline = Date().addingTimeInterval(6)
      while todos.loading && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
      }
      let indexed = todos.documents.compactMap { url, tasks in
        url.path.hasPrefix(folder.path + "/") && !tasks.isEmpty ? url.path : nil
      }
      try check(Set(indexed) == expected && !todos.documents.keys.contains { $0.path == deleted.url.path },
        "todo index traverses siblings but excludes trash, symlinks and private drafts")
    }
    workspace = root.appendingPathComponent("offline")
    searchSidebar.workspaceChanged()
    try search("萤火")
    try check(searchSidebar.results.count == 1 && searchSidebar.summary.stringValue.contains("工作空间不可用"),
      "offline workspace retains open edits but not previous disk hits")
    try search("银行")
    try check(searchSidebar.results.isEmpty, "workspace switch clears old disk hits")
    print(
      "PASS native search: open Markdown, drafts, loaded and external edits, deferred Return, long documents, linked attachments, pinyin and read-only scanning."
    )
  }

  private func searchIndexPreferenceChecks() throws {
    let id = "kangaroo-search-settings-" + UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
    guard let defaults = UserDefaults(suiteName: id) else { throw BundleFailure("Search preference suite") }
    defer {
      defaults.removePersistentDomain(forName: id)
      try? FileManager.default.removeItem(at: directory)
    }
    let isolated = WorkspaceSearchSettings(directory: directory, preferences: defaults)
    guard isolated.store == nil, !WorkspaceSearchSettings.shared.available,
      !FileManager.default.fileExists(atPath: directory.path)
    else { throw BundleFailure("Search: index enabled without consent in a private run") }
    isolated.enable()
    guard let active = isolated.store, WorkspaceSearchSettings(directory: directory, preferences: defaults).store != nil
    else { throw BundleFailure("Search: opt-in lost after restart") }
    _ = try active.prepare()
    isolated.disable()
    isolated.enable()
    guard isolated.store == nil else { throw BundleFailure("Search: index re-enabled while clearing") }
    let deadline = Date().addingTimeInterval(5)
    while isolated.clearing && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard !isolated.retry, !isolated.clearing, (try? active.prepare()) == nil,
      WorkspaceSearchSettings(directory: directory, preferences: defaults).store == nil,
      try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty
    else { throw BundleFailure("Search: index still usable after opt-out") }
  }
}
