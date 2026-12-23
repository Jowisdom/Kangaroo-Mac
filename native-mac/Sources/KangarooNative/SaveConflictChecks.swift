import AppKit
import KangarooCore

extension NativeApp {
  func saveConflictChecks() throws {
    guard NativeRuntime.checking else { throw BundleFailure("Conflict checks require an isolated window") }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("Kangaroo-Conflict-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let previous = sessions, index = activeIndex, auto = automaticSavingEnabled
    let language = NativeLanguage.current, oldRoot = workspace, drafts = draftRecoveryRoot
    automaticSavingEnabled = false
    workspace = nil
    draftRecoveryRoot = nil
    sessions = []
    activeIndex = 0
    defer {
      (window.attachedSheet as? SaveConflictPanel)?.cancelOperation(nil)
      sessions.forEach { $0.releaseEditorResources() }
      sessions = previous
      activeIndex = index
      automaticSavingEnabled = auto
      workspace = oldRoot
      draftRecoveryRoot = drafts
      NativeLanguage.current = language
      render()
      try? fm.removeItem(at: root)
    }
    func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
      guard try value() else { throw BundleFailure("Conflict review: " + label) }
    }
    func wait(_ label: String, _ done: () -> Bool) throws {
      let end = ProcessInfo.processInfo.systemUptime + 5
      while !done(), ProcessInfo.processInfo.systemUptime < end {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
      }
      try check(done(), label)
    }
    func reject(_ label: String, _ work: () throws -> Void) throws {
      do { try work() } catch { return }
      throw BundleFailure("Conflict review should reject " + label)
    }
    func note(_ text: String) -> JSONValue {
      .object(["type": .string("doc"), "content": .array([
        .object(["type": .string("heading"), "attrs": .object(["level": .number(1)]),
          "content": .array([.text("每周计划")])]),
        .paragraph("周三 · 产品讨论"), .paragraph(text), .paragraph("周五 · 发送周报")
      ])])
    }
    func panel() throws -> SaveConflictPanel {
      reviewSaveConflict()
      guard let sheet = window.attachedSheet as? SaveConflictPanel else { throw BundleFailure("No comparison sheet") }
      try wait("read comparison") { sheet.review != nil && sheet.isVisible }
      sheet.contentView?.layoutSubtreeIfNeeded()
      let refresh = sheet.contentView?.subviews.compactMap { $0 as? NSButton }
        .first(where: { $0.action == #selector(SaveConflictPanel.refreshComparison) })
      try check(refresh.map { $0.frame.width < 140 && $0.frame.width >= $0.intrinsicContentSize.width - 1 } == true,
        "compact refresh control in both languages")
      return sheet
    }
    func key(_ panel: SaveConflictPanel, _ code: UInt16, shift: Bool = false) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
      else { throw BundleFailure("Conflict key fixture") }
      panel.sendEvent(event)
    }
    NativeLanguage.current = "zh"
    let package = root.appendingPathComponent("每周计划.kangaroo")
    let local = try BundleStore.create(at: package)
    try local.save(note("周四 · 评审"))
    let tab = Session(local)
    sessions = [tab]
    render()
    change(note("周四 · 上午 10:00 评审"), session: tab, rerender: true)
    let attachment = "attachments/本机.txt", data = Data("local file".utf8)
    var edited = tab.document
    edited["content"] = .array(edited.children + [.object(["type": .string("kangarooAttachment"),
      "attrs": .object(["href": .string(DocumentAssets.encodedPath(attachment)), "label": .string("本机.txt")])])])
    change(edited, session: tab, rerender: true, assets: [attachment: data])
    edited = tab.document
    let sibling = try BundleStore(url: package)
    try sibling.save(note("周四 · 下午 2:00 评审"))
    let external = try BundleDestination.inspect(package)
    try reject("competing save") { _ = try saveSession(tab) }
    try check(tab.saveConflict && !reviewConflictButton.isHidden && canReviewSaveConflict, "conflict entry")
    let first = try panel()
    try check(first.keep.isEnabled && first.useDisk.isEnabled && first.review?.preview.identical == false,
      "different local and disk revisions")
    try check(first.review?.preview.local.text.contains(attachment) == true
      && first.review?.preview.local.originalLines.first?.1.contains(DocumentAssets.encodedPath(attachment)) == true,
      "show readable local paths and retain the actual link")
    try mediaScreenshot(first.contentView!, path: "/private/tmp/kangaroo-native-save-conflict.png")
    let save = NSMenuItem(title: "Save", action: #selector(saveDocument), keyEquivalent: "s")
    try check(!validateMenuItem(save) && focusOpenConflictReview() && current === tab && tab.dirty,
      "do not save or close the underlying note from a comparison window")
    first.makeFirstResponder(first.initialFirstResponder)
    let localPreview = first.firstResponder
    try key(first, 48)
    try check(first.firstResponder is NSTextView && first.firstResponder !== localPreview, "Tab moves to disk preview")
    try key(first, 48, shift: true)
    try check(first.firstResponder === localPreview, "Shift Tab returns to local preview")
    try key(first, 53)
    try wait("cancel") { window.attachedSheet == nil }
    try check(try current === tab && tab.dirty && tab.undo.canUndo && tab.stagedAssets[attachment] == data
      && BundleDestination.inspect(package) == external, "cancel preserves undo, staged bytes and original")

    let choice = try ConflictInput(tab, in: self).read()
    guard let occupied = choice.copyURL else { throw BundleFailure("Missing proposed copy") }
    try data.write(to: occupied)
    try reject("late filename collision") { _ = try choice.resolve(request: SearchRequest()) }
    let incoming = try ConflictInput(tab, in: self).read()
    let replaced = Data("second device".utf8)
    try reject("attachment changed immediately after copy") {
      _ = try incoming.resolve(request: SearchRequest()) { url in
        try replaced.write(to: url.appendingPathComponent(attachment))
      }
    }
    try check(try tab.stagedAssets[attachment] == data && tab.dirty
      && Data(contentsOf: incoming.copyURL!.appendingPathComponent(attachment)) == replaced,
      "keep local staged bytes and the late competing file")
    // The background job has already returned successfully. Simulate an
    // uncoordinated sync during the sheet dismissal, before the main thread
    // retires the only edited session and its staged attachment bytes.
    for path in ["document.json", attachment] {
      let input = ConflictInput(tab, in: self)
      let handoff = try input.read().resolve(request: SearchRequest())
      guard let saved = handoff.copy else { throw BundleFailure("Missing handoff copy") }
      let file = saved.url.appendingPathComponent(path)
      try replaced.write(to: file, options: .atomic)
      try check(try !applyConflictResolution(handoff, input: input, openBoth: path == attachment)
        && current === tab && tab.dirty && tab.saveConflict && tab.undo.canUndo
        && tab.document == edited && tab.stagedAssets[attachment] == data
        && Data(contentsOf: file) == replaced && BundleDestination.inspect(package) == external,
        "late package or attachment replacement keeps the original tab, undo and staged bytes")
    }
    let next = try panel()
    guard let copy = next.review?.copyURL else { throw BundleFailure("Missing copy path") }
    try check(copy != occupied, "new name after collision")
    next.keep.performClick(nil)
    try wait("open verified local sibling") { self.window.attachedSheet == nil && self.current?.store.url.path == copy.path }
    try check(try sessions.count == 2 && sessions[0].store.originalDocument == sibling.originalDocument
      && sessions[1].store.originalDocument == edited && sessions.allSatisfy { !$0.dirty && !$0.saveConflict }
      && BundleDestination.inspect(package) == external && Data(contentsOf: occupied) == data
      && Data(contentsOf: copy.appendingPathComponent(attachment)) == data, "keep both and isolate local attachment")

    let original = sessions[0]
    activateSession(original)
    try sibling.save(note("周四 · 下午 3:00 评审"))
    let clean = try panel()
    try check(clean.keep.isHidden && clean.useDisk.isEnabled, "reload a clean tab without creating a backup")
    clean.useDisk.performClick(nil)
    try wait("reload newer complete generation") { self.current !== original && self.window.attachedSheet == nil }
    try check(current?.store.originalDocument == sibling.originalDocument && sessions.count == 2, "clean disk reload")
    let partial = package.appendingPathComponent("text.md")
    try Data("partial".utf8).write(to: partial)
    let incomplete = try BundleDestination.inspect(package)
    try reject("partial sync") { _ = try sibling.readOnlyDiskVersion() }
    try check(try BundleDestination.inspect(package) == incomplete, "comparison cannot repair or modify a package")
    try fm.moveItem(at: package, to: root.appendingPathComponent("moved.kangaroo"))
    try reject("offline package") { _ = try sibling.readOnlyDiskVersion() }
    _ = try BundleStore.create(at: package)
    try reject("unrelated package with same name") { _ = try sibling.readOnlyDiskVersion() }

    NativeLanguage.current = "en"
    let source = root.appendingPathComponent("Review.MD")
    let base = "\u{feff}# Notes\r\n\r\n* __Action__\r\n\r\nPlan A\r\n"
    func bytes(_ token: String) -> Data { Data(base.replacingOccurrences(of: "Plan A", with: token).utf8) }
    try bytes("Plan A").write(to: source)
    let md = Session(try BundleStore.openMarkdown(source))
    sessions.append(md)
    activateSession(md)
    guard let body = textViews.first(where: { $0.string.contains("Plan A") }) else {
      throw BundleFailure("Missing Markdown body")
    }
    restoreSelection(.init(path: body.nodePath, range: (body.string as NSString).range(of: "Plan A")))
    body.insertText("Plan B", replacementRange: NSRange(location: NSNotFound, length: 0))
    try bytes("Plan C").write(to: source)
    let older = try ConflictInput(md, in: self).read()
    let changedFormat = String(decoding: bytes("Plan C"), as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
    try Data(changedFormat.utf8).write(to: source)
    try reject("same parsed Markdown but different raw bytes") { _ = try older.resolve(request: SearchRequest()) }
    let concurrent = try ConflictInput(md, in: self).read()
    try reject("second edit after publication") {
      _ = try concurrent.resolve(request: SearchRequest()) { _ in try bytes("Plan D").write(to: source) }
    }
    try check(try md.dirty && Data(contentsOf: source) == bytes("Plan D")
      && Data(contentsOf: concurrent.copyURL!) == bytes("Plan B"), "both revisions survive a late sync")
    let handoffInput = ConflictInput(md, in: self)
    let handoff = try handoffInput.read().resolve(request: SearchRequest())
    guard let published = handoff.copy else { throw BundleFailure("Missing Markdown handoff copy") }
    try fm.removeItem(at: published.url)
    try check(try !applyConflictResolution(handoff, input: handoffInput, openBoth: false)
      && current === md && md.dirty && md.undo.canUndo && md.document == handoffInput.document
      && md.saveConflict && Data(contentsOf: source) == bytes("Plan D"),
      "Use Disk never discards a tab after the verified Markdown sibling disappears")
    let english = try panel()
    try check(english.keep.title == "Keep Both" && md.saveConflict && english.useDisk.isEnabled,
      "manual review detects a competing update before autosave")
    guard let backup = english.review?.copyURL else { throw BundleFailure("Missing Markdown backup") }
    try mediaScreenshot(english.contentView!, path: "/private/tmp/kangaroo-native-save-conflict-en.png")
    english.setContentSize(NSSize(width: 640, height: 342))
    english.contentView?.layoutSubtreeIfNeeded()
    try mediaScreenshot(english.contentView!, path: "/private/tmp/kangaroo-native-save-conflict-compact.png")
    let keepFrame = english.keep.convert(english.keep.bounds, to: english.contentView)
    let diskFrame = english.useDisk.convert(english.useDisk.bounds, to: english.contentView)
    try check(keepFrame.maxX <= english.contentView!.bounds.maxX && diskFrame.minX >= 0
      && diskFrame.midX < keepFrame.midX, "compact actions stay visible")
    english.useDisk.performClick(nil)
    try wait("load disk and keep the local file") { self.window.attachedSheet == nil && self.current !== md }
    try check(try current?.store.url.path == source.path && current?.dirty == false && sessions.count == 3
      && Data(contentsOf: source) == bytes("Plan D") && Data(contentsOf: backup) == bytes("Plan B"),
      "Use Disk retains local edits and Markdown source formatting")
    print("PASS native conflict comparison: cancel, keep both, disk reload, identity, offline, collision, staged files, Markdown bytes and late sync.")
  }
}
