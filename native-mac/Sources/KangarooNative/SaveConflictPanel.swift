import AppKit
import KangarooCore

final class SaveConflictPanel: NSPanel {
  private weak var app: NativeApp?
  private weak var session: Session?
  private var request = SearchRequest()
  private var committing = false
  private var ended = false
  private(set) var input: ConflictInput
  private(set) var review: ConflictReview?
  private(set) var resolution: ConflictResolution?
  private(set) var openBoth = false
  private(set) var saveAsRequested = false
  private var en: Bool { input.english }
  private let localScroll = NSTextView.scrollableTextView(), diskScroll = NSTextView.scrollableTextView()
  private let localTitle = NSTextField(labelWithString: ""), diskTitle = NSTextField(labelWithString: "")
  private let message = NSTextField(wrappingLabelWithString: "")
  private let info = NSTextField(labelWithString: "")
  private let refresh = NSButton(), dismiss = NSButton(), saveAs = NSButton()
  let keep = NSButton(), useDisk = NSButton()

  init(app: NativeApp, session: Session) {
    self.app = app
    self.session = session
    input = ConflictInput(session, in: app)
    let bounds = app.window.contentView!.bounds
    let frame = NSRect(x: 0, y: 0, width: min(896, max(640, bounds.width - 54)),
      height: min(572, max(342, bounds.height - 76)))
    super.init(contentRect: frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    appearance = app.window.appearance
    title = en ? "Compare Versions" : "比较版本"
    titlebarAppearsTransparent = true
    titlebarSeparatorStyle = .none
    titleVisibility = .hidden
    backgroundColor = NativeTheme.color("editor-bg-start")
    let container = contentView!
    let heading = NSTextField(labelWithString: title + "  ·  " + session.store.url.lastPathComponent)
    heading.font = .systemFont(ofSize: 17, weight: .semibold)
    heading.lineBreakMode = .byTruncatingMiddle
    heading.setContentHuggingPriority(.defaultLow, for: .horizontal)
    heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    heading.toolTip = session.store.url.path
    let ink = NativeTheme.color("text")
    let subtle = NativeTheme.readableInk(NativeTheme.color("text-soft"), on: backgroundColor)
    heading.textColor = ink
    info.textColor = subtle
    info.lineBreakMode = .byTruncatingTail
    info.font = .systemFont(ofSize: 12)
    message.font = .systemFont(ofSize: 12)
    message.textColor = ink
    message.maximumNumberOfLines = 2
    message.lineBreakMode = .byTruncatingTail
    localTitle.stringValue = en ? "This Mac" : "本机版本"
    diskTitle.stringValue = en ? "On disk" : "磁盘版本"
    for (label, scroll) in [(localTitle, localScroll), (diskTitle, diskScroll)] {
      label.font = .systemFont(ofSize: 13, weight: .semibold)
      label.textColor = ink
      label.lineBreakMode = .byTruncatingTail
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.wantsLayer = true
      scroll.layer?.cornerRadius = 8
      scroll.layer?.borderWidth = 1
      scroll.layer?.borderColor = subtle.withAlphaComponent(0.22).cgColor
      let text = scroll.documentView as! NSTextView
      text.isEditable = false
      text.isSelectable = true
      text.textContainerInset = NSSize(width: 10, height: 11)
      text.backgroundColor = NativeTheme.color("native-toolbar-bg")
      text.setAccessibilityLabel(label.stringValue)
    }
    for (button, name, selector) in [
      (refresh, en ? "Refresh" : "刷新", #selector(refreshComparison)),
      (dismiss, NativeLanguage.text("取消"), #selector(cancelOperation(_:))),
      (keep, en ? "Keep Both" : "保留两份", #selector(keepBoth)),
      (useDisk, en ? "Use Disk Version" : "使用磁盘版", #selector(loadDisk)),
      (saveAs, en ? "Save As…" : "另存为…", #selector(chooseSaveAs))
    ] {
      button.title = name
      button.bezelStyle = .rounded
      button.target = self
      button.action = selector
    }
    refresh.keyEquivalent = "r"
    refresh.setContentHuggingPriority(.required, for: .horizontal)
    refresh.setContentCompressionResistancePriority(.required, for: .horizontal)
    refresh.keyEquivalentModifierMask = .command
    refresh.toolTip = refresh.title + " (⌘R)"
    dismiss.keyEquivalent = "\u{1b}"
    keep.toolTip = en ? "Save a local copy and open both versions" : "保存本地副本，同时打开两个版本"
    useDisk.toolTip = en ? "Back up unsaved edits before loading the version on disk" : "先备份未保存的修改，再载入磁盘版本"
    let buttons = NSStackView(views: [dismiss, saveAs, useDisk, keep])
    buttons.orientation = .horizontal
    buttons.spacing = 8
    for view in [heading, refresh, info, localTitle, diskTitle, localScroll, diskScroll, message, buttons] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(view)
    }
    let start = container.leadingAnchor, end = container.trailingAnchor
    NSLayoutConstraint.activate([
      heading.leadingAnchor.constraint(equalTo: start, constant: 22),
      heading.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
      heading.trailingAnchor.constraint(equalTo: refresh.leadingAnchor, constant: -12),
      refresh.trailingAnchor.constraint(equalTo: end, constant: -22),
      refresh.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
      info.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 5),
      info.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
      info.trailingAnchor.constraint(equalTo: refresh.trailingAnchor),
      localTitle.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
      localTitle.topAnchor.constraint(equalTo: info.bottomAnchor, constant: 15),
      localTitle.trailingAnchor.constraint(equalTo: localScroll.trailingAnchor),
      diskTitle.leadingAnchor.constraint(equalTo: diskScroll.leadingAnchor),
      diskTitle.trailingAnchor.constraint(equalTo: diskScroll.trailingAnchor),
      diskTitle.topAnchor.constraint(equalTo: localTitle.topAnchor),
      localScroll.topAnchor.constraint(equalTo: localTitle.bottomAnchor, constant: 7),
      localScroll.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
      localScroll.widthAnchor.constraint(equalTo: diskScroll.widthAnchor),
      diskScroll.leadingAnchor.constraint(equalTo: localScroll.trailingAnchor, constant: 14),
      diskScroll.trailingAnchor.constraint(equalTo: refresh.trailingAnchor),
      diskScroll.topAnchor.constraint(equalTo: localScroll.topAnchor),
      diskScroll.bottomAnchor.constraint(equalTo: localScroll.bottomAnchor),
      message.topAnchor.constraint(equalTo: localScroll.bottomAnchor, constant: 10),
      message.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
      message.trailingAnchor.constraint(equalTo: refresh.trailingAnchor),
      message.heightAnchor.constraint(equalToConstant: 34),
      buttons.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 8),
      buttons.trailingAnchor.constraint(equalTo: refresh.trailingAnchor),
      buttons.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16)
    ])
    initialFirstResponder = localScroll.documentView
    setActions(available: false)
  }

  private func setActions(available: Bool, failed: Bool = false) {
    saveAs.isHidden = !failed
    keep.isHidden = !input.dirty || failed
    keep.isEnabled = available && review?.copyURL != nil
    useDisk.isHidden = failed
    useDisk.isEnabled = available && (input.dirty ? review?.copyURL != nil : review?.changed == true)
    refresh.isEnabled = !committing
    keep.keyEquivalent = keep.isEnabled ? "\r" : ""
    useDisk.keyEquivalent = !input.dirty && useDisk.isEnabled ? "\r" : ""
  }

  private func setMessage(_ value: String) {
    message.stringValue = value
    message.toolTip = value
    NSAccessibility.post(element: message, notification: .valueChanged)
  }

  private func render(_ side: ConflictPreview.Side, in scroll: NSScrollView, color: NSColor) {
    let text = scroll.documentView as! NSTextView
    let string = NSMutableAttributedString(string: side.text, attributes: [
      .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NativeTheme.color("text")
    ])
    for range in side.highlights {
      string.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.24), range: range)
    }
    for (range, raw) in side.originalLines {
      string.addAttribute(.toolTip, value: raw, range: range)
    }
    text.textStorage?.setAttributedString(string)
    text.scrollRangeToVisible(side.highlights.first ?? NSRange(location: 0, length: 0))
  }

  private func currentInputIsValid() -> Bool {
    guard let session, let app else { return false }
    return app.current === session && input.matches(session) && app.automaticSaveJobs[session.tabID] == nil
      && app.pendingComposition == nil && !app.rendererClosed && !app.terminationApproved
      && !app.terminationRequestPending && !app.windowCloseRequestPending && app.calendarWorkspace == nil
  }

  func returnToReview() {
    makeKeyAndOrderFront(nil)
    info.stringValue = en ? "Finish comparing or press Esc before closing the window or quitting."
      : "请先完成比较，或按 Esc 取消，再关闭窗口或退出。"
    NSAccessibility.post(element: info, notification: .valueChanged)
  }

  private func protectLocalEdits() {
    guard let app, let session, input.dirty, currentInputIsValid() else { return }
    app.cancelAutomaticSaveTimer(for: session)
    session.automaticSaveError = en ? "The file on disk has changed." : "磁盘版本已更改。"
    session.saveConflict = true
    app.scheduleDraftCheckpoint(session)
    app.flushDraftCheckpoint(session)
    app.refreshTitle()
  }

  private func fail(_ error: Error) {
    committing = false
    review = nil
    info.stringValue = en ? "No version was loaded. Your edits are still in the tab." : "未载入新版本，当前标签的修改已保留。"
    setMessage(((error as? ConflictFailure) ?? .destination).message(en))
    setActions(available: false, failed: true)
  }

  @objc func refreshComparison() {
    guard !committing, !ended, let app, let session, app.current === session else { return }
    input = ConflictInput(session, in: app)
    request.cancel()
    request = SearchRequest()
    let token = request, snapshot = input
    review = nil
    setActions(available: false)
    info.stringValue = en ? "Checking the file on disk…" : "正在验证磁盘版本…"
    setMessage("")
    (diskScroll.documentView as? NSTextView)?.string = ""
    diskTitle.stringValue = en ? "On disk" : "磁盘版本"
    refresh.isEnabled = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
      guard let self, !token.cancelled, self.review == nil else { return }
      token.cancel()
      self.fail(ConflictFailure.unavailable)
    }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result { try snapshot.read() }
      var fallback: ConflictPreview.Side?
      if case .failure = result, let text = try? Markdown.render(snapshot.document, style: .literalSafe) {
        fallback = ConflictPreview(text, text).local
      }
      let local = fallback
      DispatchQueue.main.async {
        guard let self, !token.cancelled, !self.ended else { return }
        token.cancel()
        guard self.currentInputIsValid() else { self.fail(ConflictFailure.stale); return }
        switch result {
        case .failure(let error):
          if let local { self.render(local, in: self.localScroll, color: .systemOrange) }
          self.fail(error)
        case .success(let review): self.showReview(review)
        }
      }
    }
  }

  private func showReview(_ review: ConflictReview) {
    self.review = review
    if review.changed { protectLocalEdits() }
    let preview = review.preview
    render(preview.local, in: localScroll, color: .systemOrange)
    render(preview.remote, in: diskScroll, color: .systemBlue)
    let rev = review.disk.manifest["revision"].int
    diskTitle.stringValue = (en ? "On disk" : "磁盘版本") + (rev > 0 ? (en ? "  ·  Revision \(rev)" : "  ·  第 \(rev) 版") : "")
    localTitle.stringValue = input.dirty ? (en ? "This Mac  ·  Unsaved edits" : "本机版本  ·  有未保存修改") : (en ? "This Mac" : "本机版本")
    let clipped = preview.local.clipped || preview.remote.clipped || preview.approximate
    info.stringValue = preview.identical
      ? (en ? "The text matches. Formatting or file metadata can still differ." : "正文相同，格式或文件信息仍可能不同。")
      : clipped ? (en ? "Highlighted text differences · Partial preview" : "已高亮正文差异 · 仅预览部分内容")
      : (en ? "Changed lines are highlighted. Attachments are not compared." : "已高亮正文有变化的行。此处不比较附件。")
    if let copyURL = review.copyURL {
      let sibling = copyURL.deletingLastPathComponent().path == input.source.url.deletingLastPathComponent().path
      let location = sibling ? (en ? "beside the original" : "原文件旁") : (en ? "in the workspace root" : "工作空间根目录")
      setMessage(en
        ? "Both actions save “\(copyURL.lastPathComponent)” \(location). Keep Both also opens the local copy."
        : "两种操作都会在\(location)保存“\(copyURL.lastPathComponent)”。选择“保留两份”会同时打开本地副本。")
    } else if review.changed {
      setMessage(en ? "This tab has no unsaved edits. Load the verified version from disk?" : "当前标签没有未保存的修改。要载入已验证的磁盘版本吗？")
    } else {
      setMessage(en ? "No external changes since the last save or open." : "自上次打开或保存以来，磁盘文件没有变化。")
    }
    setActions(available: true)
  }

  @objc private func keepBoth() { resolve(openBoth: true) }
  @objc private func loadDisk() { resolve(openBoth: false) }
  private func resolve(openBoth: Bool) {
    guard let review, !committing, !ended, openBoth ? keep.isEnabled : useDisk.isEnabled else { return }
    guard currentInputIsValid() else { fail(ConflictFailure.stale); return }
    committing = true
    request = SearchRequest()
    let token = request
    setActions(available: false)
    setMessage(en ? "Verifying both versions… Closing keeps this tab and any published copy."
      : "正在校验两个版本… 此时关闭会保留当前标签及已保存的副本。")
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result { try review.resolve(request: token) }
      DispatchQueue.main.async {
        guard let self, !self.ended, !token.cancelled else { return }
        guard self.currentInputIsValid() else { self.fail(ConflictFailure.stale); return }
        switch result {
        case .failure(let error): self.fail(error)
        case .success(let resolution):
          self.resolution = resolution
          self.openBoth = openBoth
          self.finish()
        }
      }
    }
  }

  @objc private func chooseSaveAs() {
    guard !committing, currentInputIsValid() else { return }
    saveAsRequested = true
    finish()
  }

  private func finish() {
    guard !ended else { return }
    ended = true
    request.cancel()
    sheetParent?.endSheet(self)
  }

  override func cancelOperation(_ sender: Any?) { finish() }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
      switch event.keyCode {
      case 53: finish(); return
      case 48:
        // Read-only text views can consume Tab. Ensure the comparison and
        // every currently available choice remain reachable both ways.
        var stops = [localScroll.documentView, diskScroll.documentView].compactMap { $0 }
        let actions = [refresh, dismiss, saveAs, useDisk, keep].filter { $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor }
        stops += actions
        guard !stops.isEmpty else { break }
        let backwards = event.modifierFlags.contains(.shift)
        let current = stops.firstIndex { $0 === firstResponder } ?? (backwards ? 0 : -1)
        for step in 1...stops.count {
          let index = (current + (backwards ? -step : step) + stops.count) % stops.count
          if makeFirstResponder(stops[index]) { return }
        }
      case 36, 76:
        if let button = firstResponder as? NSButton, button.isEnabled, !button.isHiddenOrHasHiddenAncestor {
          if !event.isARepeat { button.performClick(nil) }
          return
        }
      default: break
      }
    }
    super.sendEvent(event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection([.command, .control, .shift, .option]) == .command,
      event.charactersIgnoringModifiers == "w" { finish(); return true }
    return super.performKeyEquivalent(with: event)
  }
}
