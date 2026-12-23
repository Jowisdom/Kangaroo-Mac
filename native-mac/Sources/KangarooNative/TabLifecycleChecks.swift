import AppKit
import KangarooCore

extension NativeApp {
  func tabPerformanceChecks() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("native-tab-speed-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    for size in [8, 120] {
      workspace = nil
      reloadWorkspaceTree()
      sessions = try (0..<2).map { tab in
        let store = try BundleStore.create(at: root.appendingPathComponent("Note-\(size)-\(tab).kangaroo"))
        try store.save(.object(["type": .string("doc"), "content": .array((0..<size).map {
          .paragraph("标签 \(tab) 第 \($0) 段 今天的工作笔记 Kangaroo 文档测试 😀")
        })]))
        return Session(store)
      }
      activeIndex = 0
      render()
      restoreTabState()
      for withWorkspace in [false, true] {
        if withWorkspace {
          for index in 0..<80 {
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder-\(index)"),
              withIntermediateDirectories: true)
          }
          workspace = root
          reloadWorkspaceTree()
        }
        // Measure synchronous activation through layout, excluding the two warm-up switches.
        var times = [Double]()
        for i in 0..<9 {
          try autoreleasepool {
            restoreSelection(EditorSelection(path: [2], range: NSRange(location: 3, length: 0)))
            let target = 1 - activeIndex
            let row = workspaceRow(sessions[target].store.url)
            let start = CACurrentMediaTime()
            activateSession(sessions[target])
            window.contentView?.layoutSubtreeIfNeeded()
            if i >= 2 { times.append((CACurrentMediaTime() - start) * 1000) }
            guard activeIndex == target, textViews.first?.string.hasPrefix("标签 \(target) ") == true,
              !withWorkspace || (row?.state == .on && row === workspaceRow(sessions[target].store.url))
            else { throw BundleFailure("Tab switch lost the editor or rebuilt the workspace tree") }
          }
        }
        let median = times.sorted()[times.count / 2]
        print("PASS native tab switch: \(size) paragraphs, workspace=\(withWorkspace), median \(median) ms")
      }
    }
  }

  func tabLifecycleChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let previousPreferences = tabPreferences
    let previousApproval = terminationApproved
    let previousHistory = recentlyClosedTabs
    let previousUnavailable = unavailablePins
    unavailablePins = []
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-tabs-" + UUID().uuidString)
    let suite = "kangaroo.tabs.checks." + UUID().uuidString
    tabPreferences = UserDefaults(suiteName: suite)!
    recentlyClosedTabs = []
    sessions = []
    activeIndex = 0
    defer {
      sessions.forEach { $0.undo.removeAllActions() }
      tabPreferences.removePersistentDomain(forName: suite)
      tabPreferences = previousPreferences
      recentlyClosedTabs = previousHistory
      unavailablePins = previousUnavailable
      terminationApproved = previousApproval
      sessions = previous
      activeIndex = previousIndex
      render()
      try? FileManager.default.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Tabs: " + label) }
    }
    guard let fileMenu = NSApp.mainMenu?.items.first(where: { $0.title == "文件" })?.submenu,
      let reopen = fileMenu.items.first(where: { $0.action == #selector(reopenClosedTab) }) else {
      throw BundleFailure("Tabs: Reopen Closed Tab is missing from the File menu")
    }
    try check(reopen.keyEquivalent == "T" && reopen.keyEquivalentModifierMask.contains(.command)
      && !validateMenuItem(reopen), "Shift-Command-T starts disabled")
    let windowMenu = NSApp.mainMenu?.items.first { $0.identifier?.rawValue == "window-menu" }?.submenu
    let shown = windowMenu?.items.filter { !$0.isHidden && !$0.isSeparatorItem }
    try check(shown?.map(\.title) == (windowMenu?.title == "Window" ? ["Minimize", "Zoom", "Enter Full Screen", "Bring All to Front"] : ["最小化", "缩放", "进入全屏", "移到最前"])
      && shown?.first?.keyEquivalent == "m", "v3 window menu and minimize shortcut")
    // AppKit may install additional hidden window actions. Check our exact bindings.
    for (action, key, modifiers): (Selector, String, NSEvent.ModifierFlags) in [
      (#selector(nextTab), "]", [.command, .shift]), (#selector(previousTab), "[", [.command, .shift]),
      (#selector(nextTab), "\t", [.control]), (#selector(previousTab), "\t", [.control, .shift]),
    ] {
      try check(windowMenu?.items.contains { $0.action == action && $0.keyEquivalent == key
        && $0.keyEquivalentModifierMask == modifiers && $0.isHidden && $0.allowsKeyEquivalentWhenHidden } == true,
        "tab navigation shortcut \(action) \(key) \(modifiers.rawValue)")
    }
    func make(_ title: String, lines: Int = 1) throws -> Session {
      let store = try BundleStore.create(at: root.appendingPathComponent(title + ".kangaroo"))
      try store.save(
        .object([
          "type": .string("doc"),
          "content": .array((0..<lines).map { .paragraph("中文 😀 标签内容 \($0)") }),
        ]))
      return Session(store)
    }
    let a = try make("编辑中的中文文档", lines: 40)
    let b = try make("资料")
    let c = try make("参考")
    sessions = [a, b, c]
    render()
    restoreSelection(EditorSelection(path: [12], range: NSRange(location: 3, length: 2)))
    a.searchQuery = "中文"
    b.searchQuery = "资料"
    window.contentView?.layoutSubtreeIfNeeded()
    editorScroll.contentView.scroll(to: NSPoint(x: 0, y: 280))
    editorScroll.reflectScrolledClipView(editorScroll.contentView)
    let scroll = editorScroll.contentView.bounds.origin
    let originalBlocks = blocks, originalText = focused, originalTab = currentTabButton
    func pressTab(_ session: Session, slip: Bool = false) throws {
      window.contentView?.layoutSubtreeIfNeeded()
      guard let button = tabs.arrangedSubviews.compactMap({ $0 as? ThemeTabButton })
        .first(where: { $0.session === session }) else { throw BundleFailure("Missing tab") }
      let point = button.convert(NSPoint(x: button.bounds.midX, y: slip ? 1 : button.bounds.midY), to: nil)
      func mouse(_ type: NSEvent.EventType, _ location: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
      }
      let down = mouse(.leftMouseDown, point)
      try check(button.acceptsFirstMouse(for: down), "first click in inactive window")
      window.sendEvent(mouse(.mouseMoved, point))
      window.sendEvent(down)
      try check(current === session && button.state == .on, "tab switches immediately on press")
      let end = slip ? button.convert(NSPoint(x: button.bounds.midX, y: -2), to: nil) : point
      if slip { window.sendEvent(mouse(.leftMouseDragged, end)) }
      window.sendEvent(mouse(.leftMouseUp, end))
      try check(current === session && sessions.count == 3, "release preserves selected tab")
    }
    try pressTab(b, slip: true)
    try check(originalBlocks.isHidden && editorPage.frame.height < originalBlocks.frame.height,
      "inactive notes do not extend the active scroll range")
    restoreSelection(EditorSelection(path: [0], range: NSRange(location: 0, length: 2)))
    try pressTab(a)
    try check(blocks === originalBlocks && !blocks.isHidden && focused === originalText
      && currentTabButton === originalTab && originalTab?.state == .on, "reuse editor and tab controls")
    try check(
      focused?.nodePath == [12] && focused?.selectedRange() == NSRange(location: 3, length: 2),
      "UTF-16 caret and block restored")
    try check(
      abs(editorScroll.contentView.bounds.origin.y - scroll.y) < 1,
      "scroll restored independently of caret")
    try check(
      searchSidebar.input.stringValue == "中文" && b.searchQuery == "资料", "per-tab query restored")
    focused!.setMarkedText(
      "输入法", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    try pressTab(b)
    try check(
      a.document.children[12].children.contains { $0["text"].string.contains("输入法") }
        && pendingComposition == nil, "tab switch commits composition")
    try check(
      a.dirty && a.undo.canUndo && !b.dirty && !b.undo.canUndo, "independent dirty/undo state")
    activateSession(a)
    let composed = a.document
    a.undo.undo()
    try check(!a.dirty, "composition undo after tab switch")
    a.undo.redo()
    try check(a.document == composed, "composition redo after tab switch")
    var requests = 0
    try check(
      try !closeSessions(
        [a],
        decision: { _ in
          requests += 1
          return .cancel
        }), "cancel close")
    try check(
      requests == 1 && sessions.count == 3 && current === a && a.document == composed && recentlyClosedTabs.isEmpty,
      "cancel retains active document")

    let bytes = Data([0, 255, 13, 10])
    let asset = "attachments/pending.bin"
    a.stagedAssets[asset] = bytes
    a.document["content"] = .array(
      a.document.children + [
        .object([
          "type": .string("kangarooAttachment"),
          "attrs": .object(["href": .string(asset), "label": .string("暂存文件")]),
        ])
      ])
    let saved = a.document
    try check(try closeSessions([a], decision: { _ in .save }), "save and close")
    try check(!a.dirty && !Session(a.store).dirty,
      "attachment-ending document and reopened typing paragraph both represent the saved state")
    try check(
      try BundleStore(url: a.store.url).originalDocument == saved, "close saves exact rich document"
    )
    try check(
      try Data(contentsOf: a.store.url.appendingPathComponent(asset)) == bytes,
      "close saves pending attachment")
    try check(
      current === b && !a.undo.canUndo && a.stagedAssets.isEmpty,
      "closed session releases undo and staged data")

    let originalB = try Data(contentsOf: b.store.url.appendingPathComponent("document.json"))
    change(
      .object(["type": .string("doc"), "content": .array([.paragraph("放弃的修改")])]), session: b,
      rerender: true)
    b.stagedAssets[asset] = bytes
    try FileManager.default.createDirectory(
      at: b.previewDirectory, withIntermediateDirectories: true)
    try bytes.write(to: b.previewDirectory.appendingPathComponent("preview.bin"))
    try check(try closeSessions([b], decision: { _ in .discard }), "discard and close")
    try check(
      try Data(contentsOf: b.store.url.appendingPathComponent("document.json")) == originalB,
      "discard does not write document")
    try check(
      !FileManager.default.fileExists(atPath: b.previewDirectory.path) && b.stagedAssets.isEmpty
        && !b.undo.canUndo, "discard cleans preview and undo")

    try check(validateMenuItem(reopen) && recentlyClosedTabs.count == 2, "approved closes enable reopening")
    fileMenu.performActionForItem(at: fileMenu.index(of: reopen))
    guard let diskB = current else { throw BundleFailure("Tabs: missing reopened tab") }
    try check(diskB !== b && diskB.store.url.path == b.store.url.path && !diskB.dirty && !diskB.undo.canUndo
      && diskB.document == b.store.originalDocument && diskB.stagedAssets.isEmpty, "reopen only the saved revision")
    _ = try closeSessions([diskB], remember: false)
    let draft = try newUntitledDocument()
    draft.document["content"] = .array([.paragraph("明确放弃")])
    _ = try closeSessions([draft], decision: { _ in .discard })
    try check(recentlyClosedTabs.count == 1 && recentlyClosedTabs.first?.path == a.store.url.path,
      "explicit discard of a draft never remembers its temporary path")

    let d = try make("批量关闭甲")
    let e = try make("批量关闭乙")
    sessions += [d, e]
    activateSession(d)
    d.document["content"] = .array([.paragraph("甲的修改")])
    e.document["content"] = .array([.paragraph("乙的修改")])
    try check(
      try !closeSessions([d, e], decision: { $0 === d ? .discard : .cancel }), "batch cancel")
    try check(
      sessions.count == 3 && current === d && d.dirty && e.dirty && recentlyClosedTabs.count == 1,
      "batch cancel leaves tabs and history unchanged")
    let outside = try BundleStore(url: e.store.url)
    try outside.save(.object(["type": .string("doc"), "content": .array([.paragraph("外部修改")])]))
    e.stagedAssets[asset] = bytes
    var conflict = false
    do { _ = try closeSessions([e], decision: { _ in .save }) } catch { conflict = true }
    try check(
      conflict && sessions.contains { $0 === e } && e.dirty && e.stagedAssets[asset] == bytes,
      "save conflict keeps dirty tab and assets")
    try check(
      try BundleStore(url: e.store.url).originalDocument == outside.originalDocument,
      "failed close preserves external edit")
    _ = try closeSessions([d, e], decision: { _ in .discard })

    sessions += [
      Session(try BundleStore(url: a.store.url)), Session(try BundleStore(url: b.store.url)),
    ]
    let reopenedA = sessions[1]
    let reopenedB = sessions[2]
    activateSession(reopenedB)
    setPinned(reopenedA, true)
    try check(
      sessions.first === reopenedA && current === reopenedB, "pin sorts without changing active tab"
    )
    try check(
      tabPreferences.stringArray(forKey: Self.pinnedTabsKey) == [a.store.url.path], "pin preference"
    )
    try check(!moveTab(c, before: reopenedA), "pinned position protected")
    try check(
      moveTab(reopenedB, before: c) && sessions[1] === reopenedB && current === reopenedB,
      "move before preserves active identity")
    try check(
      moveTab(reopenedB, before: c, placeAfter: true) && sessions.last === reopenedB, "move after")
    let others = tabMenu(for: c).items.first { $0.identifier?.rawValue == "others" }!
    tabMenuAction(others)
    try check(
      sessions.count == 2 && sessions[0] === reopenedA && current === c,
      "close others retains pinned tabs")
    activateSession(reopenedA)
    let copy = root.appendingPathComponent("固定的副本.kangaroo")
    try saveCurrentDocumentAs(to: copy)
    try check(
      tabPreferences.stringArray(forKey: Self.pinnedTabsKey) == [copy.path],
      "Save As updates pinned path")
    let offline = root.appendingPathComponent("离线硬盘/另一个固定标签.kangaroo")
    tabPreferences.set(
      [copy.path, copy.path, offline.path, root.appendingPathComponent("缺失.kangaroo").path],
      forKey: Self.pinnedTabsKey)
    sessions = []
    activeIndex = 0
    render()
    restorePinnedTabs()
    try check(
      sessions.count == 1 && current?.pinned == true && current?.store.url.path == copy.path,
      "startup restores pins and filters missing/duplicate paths")
    persistPinnedTabs()
    try check(tabPreferences.stringArray(forKey: Self.pinnedTabsKey) == [copy.path, offline.path]
      && unavailablePins.count == 1, "retain offline pins but drop duplicates and deleted files")
    _ = try BundleStore.create(at: offline)
    open(offline)
    try check(current?.pinned == true && unavailablePins.isEmpty, "manual reconnect restores pin")
    _ = try closeSessions([current!], remember: false)
    try check(tabPreferences.stringArray(forKey: Self.pinnedTabsKey) == [copy.path],
      "closing the reconnected tab explicitly removes its pin")

    for index in 0..<6 { sessions.append(try make("宽度测试 " + String(repeating: "文", count: index + 1))) }
    render()
    window.contentView?.layoutSubtreeIfNeeded()
    tabScroll.layoutSubtreeIfNeeded()
    tabs.layoutSubtreeIfNeeded()
    let widths = tabs.arrangedSubviews.map { $0.frame.width }
    try check(widths.allSatisfy { $0 >= 99 && $0 <= 181 && abs($0 - widths[0]) <= 1 },
      "v3 macOS equal tab widths: \(widths)")
    for index in 0..<15 { sessions.append(try make("标签 \(index) · 项目资料与长标题")) }
    render()
    activateSession(sessions.last!)
    window.contentView?.layoutSubtreeIfNeeded()
    tabScroll.layoutSubtreeIfNeeded()
    try check(
      tabs.frame.width > tabScroll.contentView.bounds.width + 100, "many tabs overflow horizontally"
    )
    try check(tabScroll.contentView.bounds.origin.x > 0, "active overflow tab revealed")
    let last = current!
    nextTab()
    try check(current === sessions.first, "next wraps")
    previousTab()
    try check(current === last, "previous wraps")
    let inactive = sessions[1]
    activateSession(inactive)
    activateSession(last)
    let stale = recentEditors.first { $0.id == inactive.tabID }?.blocks
    inactive.document["content"] = .array([.paragraph("后台更新")])
    activateSession(inactive)
    try check(stale != nil && stale?.superview == nil && textViews.first?.string == "后台更新",
      "discard an obsolete editor when a background tab changes")
    activateSession(sessions[2])
    activateSession(sessions[3])
    activateSession(last)
    try check(recentEditors.count == 2 && !recentEditors.contains { $0.id == inactive.tabID },
      "evict the least recently used editor")
    let closeMenu = NSApp.mainMenu!.items.first { $0.title == "文件" }!.submenu!.items.first {
      $0.action == #selector(closeCurrentTab)
    }!
    try check(closeMenu.keyEquivalent == "w" && validateMenuItem(closeMenu), "Cmd-W closes tab")
    tabScroll.scrollTabs(by: -100000)
    try check(tabScroll.contentView.bounds.origin.x == 0, "wheel clamps at first tab")
    let viewport = tabScroll.contentView.convert(tabScroll.contentView.bounds, to: nil)
    let documentOrigin = editorScroll.contentView.bounds.origin
    tabScroll.scrollDrag(at: NSPoint(x: viewport.maxX - 2, y: viewport.midY))
    let offset = tabScroll.contentView.bounds.minX
    tabScroll.scrollDrag(at: NSPoint(x: viewport.midX, y: viewport.midY))
    try check(offset > 0 && tabScroll.contentView.bounds.minX == offset, "drag scrolls at edge only")
    tabScroll.scrollDrag(at: NSPoint(x: viewport.minX + 2, y: viewport.midY))
    try check(tabScroll.contentView.bounds.minX < offset && editorScroll.contentView.bounds.origin == documentOrigin,
      "drag scrolls back without changing document viewport")
    tabScroll.scrollTabs(by: 100000)
    try check(
      abs(tabScroll.contentView.bounds.maxX - tabs.frame.maxX) < 1, "wheel clamps at last tab")
    try check(
      !tabScroll.hasHorizontalScroller
        && tabScroll.contentView.bounds.height >= ThemeTabButton.height,
      "hidden scrollbar retains full-height tabs")
    try mediaScreenshot(window.contentView!, path: "/private/tmp/kangaroo-native-tabs.png")
    openMathEditor(path: nil, block: false)
    mathEditor?.window?.makeKeyAndOrderFront(nil)
    closeCurrentTab()
    try check(
      mathEditor == nil && current === last, "Cmd-W in formula panel leaves document tab open")
    window.makeKeyAndOrderFront(nil)
    openMathEditor(path: nil, block: false)
    let formulaPanel = mathEditor!.window!
    window.makeKeyAndOrderFront(nil)
    let button = tabs.arrangedSubviews.compactMap { $0 as? ThemeTabButton }.first {
      $0.session === last
    }!
    let close = button.subviews.compactMap { $0 as? NSButton }.first!
    close.performClick(nil)
    try check(!sessions.contains { $0 === last }, "actual native close button")
    try check(
      mathEditor == nil && !formulaPanel.isVisible, "closing document closes its formula panel")
    terminationApproved = true
    try check(
      windowShouldClose(window) && applicationShouldTerminate(NSApp) == .terminateNow,
      "approved window close does not prompt twice")
    terminationApproved = false
    let newest = sessions.suffix(10).map { $0.store.url.path }
    _ = try closeSessions(sessions, decision: { _ in .discard })
    try check(
      current == nil && sessions.isEmpty && recentEditors.isEmpty && tabs.arrangedSubviews.isEmpty
        && !validateMenuItem(closeMenu), "last tab leaves empty window")
    try check(
      tabPreferences.stringArray(forKey: Self.pinnedTabsKey) == [],
      "closed pinned tabs removed from preference")
    try check(recentlyClosedTabs.map(\.path) == newest && validateMenuItem(reopen),
      "empty window retains at most ten recently closed paths")
    let removed = recentlyClosedTabs[9]
    try check(removed.deletingLastPathComponent().path == root.path, "missing-file test fixture is isolated")
    try FileManager.default.removeItem(at: removed)
    open(recentlyClosedTabs[8])
    reopenClosedTab()
    try check(sessions.count == 2 && current?.store.url.path == newest[7] && recentlyClosedTabs.count == 7,
      "skip a missing path and an already reopened tab")
    _ = try closeSessions(sessions, remember: false)
    recentlyClosedTabs = []
    let markdown = root.appendingPathComponent("独立笔记.md")
    try Data("旧版".utf8).write(to: markdown)
    open(markdown)
    _ = try closeSessions(sessions)
    try Data("新版本".utf8).write(to: markdown)
    reopenClosedTab()
    try check(current?.store.isMarkdownFile == true && focused?.string == "新版本" && !validateMenuItem(reopen),
      "reopen standalone Markdown from disk in an empty window")
    _ = try closeSessions(sessions)
    try FileManager.default.removeItem(at: markdown)
    reopenClosedTab()
    try check(sessions.isEmpty && !validateMenuItem(reopen), "missing files do not trigger an open dialog")
    print("PASS Reopen Closed Tab: saved files only, cancellation, discarded edits, Markdown, missing and open paths, ten-item limit.")
    print(
      "PASS native tabs: close/save/discard/cancel, batch cancellation, external conflicts, attachments, IME, per-tab selection/scroll/search/undo, pin restoration, Save As, reorder, overflow, close button and keyboard cycling."
    )
  }
}
