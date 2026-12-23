import AppKit
import KangarooCore

/// A document-local find bar. The workspace sidebar can search by sound,
/// metadata and file name. Only literal body matches are eligible for edits.
final class DocumentFindBar: NSView, NSSearchFieldDelegate {
  weak var owner: NativeApp?
  private weak var session: Session?
  private var barHeight: NSLayoutConstraint!
  private var expanded = false
  private var compact = false
  private var applying = false
  private var pending: SearchRequest?
  private let queue = DispatchQueue(label: "Kangaroo.find-in-document", qos: .userInitiated)
  private var revision: UInt64?
  private var matches: DocumentFindMatches?
  private(set) var index: Int?
  private weak var preview: BlockTextView?
  private var previewRange = NSRange()
  private let highlighted = NSHashTable<BlockTextView>.weakObjects()
  private let scope = NSTextField(labelWithString: "")
  let query = NSSearchField(), replacement = NSTextField()
  let count = NSTextField(labelWithString: "")
  let previous = NSButton(), next = NSButton(), close = NSButton(), disclosure = NSButton()
  let replace = NSButton(), replaceAll = NSButton(), matchCase = NSButton()
  override var isFlipped: Bool { true }
  var hitCount: Int { matches?.hits.count ?? 0 }
  var activeHit: DocumentFindMatches.Hit? { index.flatMap { matches?.hits[$0] } }
  var ownsField: Bool { query.currentEditor() != nil || replacement.currentEditor() != nil }
  private var sensitive: Bool { matchCase.state == .on }
  private var english: Bool { NativeLanguage.current == "en" }

  func install(in center: NSView, owner: NativeApp) {
    self.owner = owner
    owner.documentSplit.findBar = self
    isHidden = true
    translatesAutoresizingMaskIntoConstraints = false
    center.addSubview(self)
    barHeight = heightAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      barHeight, topAnchor.constraint(equalTo: center.topAnchor, constant: 2),
      leadingAnchor.constraint(equalTo: owner.editorScroll.leadingAnchor),
      trailingAnchor.constraint(equalTo: owner.editorScroll.trailingAnchor)
    ])
    owner.themeSurface(self, "native-toolbar-bg")
    addChromeSeparator(.bottom)
    for field in [query as NSTextField, replacement] {
      field.delegate = self
      field.usesSingleLineMode = true
      field.bezelStyle = .roundedBezel
      field.font = .systemFont(ofSize: 13)
      addSubview(field)
    }
    query.sendsSearchStringImmediately = true
    replacement.isEditable = true
    count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    count.alignment = .center
    count.lineBreakMode = .byTruncatingMiddle
    count.identifier = .init("theme-muted")
    addSubview(count)
    scope.identifier = .init("theme-muted")
    scope.font = .systemFont(ofSize: 11, weight: .medium)
    addSubview(scope)
    for (button, action) in [(disclosure, #selector(toggleReplace)), (previous, #selector(back)),
      (next, #selector(forward)), (close, #selector(done)), (matchCase, #selector(caseChanged)),
      (replace, #selector(replaceOne)), (replaceAll, #selector(replaceEverywhere))] {
      button.target = self
      button.action = action
      button.bezelStyle = .roundRect
      button.controlSize = .small
      button.isBordered = button === replace || button === replaceAll || button === matchCase
      addSubview(button)
    }
    matchCase.setButtonType(.pushOnPushOff)
    matchCase.title = "Aa"
    refreshLanguage()
  }

  func refreshLanguage() {
    scope.stringValue = english ? "This Note" : "仅本文"
    query.placeholderString = english ? "Find in Note" : "在本文中查找"
    replacement.placeholderString = english ? "Replace with" : "替换为"
    for field in [query as NSTextField, replacement] { field.setAccessibilityLabel(field.placeholderString) }
    func symbol(_ button: NSButton, _ name: String, _ title: String) {
      button.title = ""
      button.image = NSImage(systemSymbolName: name, accessibilityDescription: title)
      button.imagePosition = .imageOnly
      button.toolTip = title
      button.setAccessibilityLabel(title)
    }
    symbol(previous, "chevron.up", english ? "Previous match (⇧⌘G)" : "上一个匹配项 (⇧⌘G)")
    symbol(next, "chevron.down", english ? "Next match (⌘G)" : "下一个匹配项 (⌘G)")
    symbol(close, "xmark", english ? "Close (Esc)" : "关闭 (Esc)")
    symbol(disclosure, expanded ? "chevron.down" : "chevron.right",
      expanded ? (english ? "Hide Replace" : "收起替换") : (english ? "Show Replace" : "展开替换"))
    matchCase.toolTip = english ? "Match case" : "区分大小写"
    matchCase.setAccessibilityLabel(matchCase.toolTip)
    replace.title = english ? "Replace" : "替换"
    replaceAll.title = english ? "Replace All" : "全部替换"
    replace.toolTip = english ? "Replace this match (Return)" : "替换当前匹配项（回车）"
    replaceAll.toolTip = english ? "Replace all in this note only" : "仅替换当前文档内的匹配项"
    replacement.toolTip = english ? "Leave empty to delete matched text" : "留空可删除匹配文字"
    query.toolTip = english ? "Find literal text in this note. Return advances to the next match."
      : "查找当前文档中的原文。按回车查找下一个。"
    updateControls()
  }

  // Decide the row count before Auto Layout positions the editor scroll
  // view. Changing constraints inside layout() leaves a stale clip height.
  func setEditorWidth(_ width: CGFloat) {
    guard let barHeight, !isHidden else { return }
    compact = width - (owner?.formatWidth?.constant ?? 0) - 1 < 310
    let height: CGFloat = (expanded ? 69 : 38) + (compact ? 30 : 0)
    if barHeight.constant != height { barHeight.constant = height }
  }

  override func layout() {
    super.layout()
    let narrow = bounds.width < 380
    let inset: CGFloat = narrow ? 5 : 11
    let gap: CGFloat = narrow ? 2 : 5
    let side: CGFloat = narrow ? 20 : 24
    var right = bounds.width - inset
    func place(_ view: NSView, width: CGFloat, y: CGFloat, height: CGFloat = 24) {
      right -= width
      view.frame = NSRect(x: right, y: y, width: width, height: height)
      right -= gap
    }
    place(close, width: side, y: 7)
    // The system search field reserves space for its magnifier and clear
    // button. On a narrow split move actions below both full-width fields.
    if compact {
      scope.isHidden = true
      place(matchCase, width: 29, y: 7)
      disclosure.frame = .init(x: inset, y: 7, width: side, height: 24)
      let left = disclosure.frame.maxX + gap
      query.frame = .init(x: left, y: 7, width: max(1, right - left), height: 24)
      replacement.frame = .init(x: inset, y: 38, width: max(1, bounds.width - 2 * inset), height: 24)
      right = bounds.width - inset
      let actions: CGFloat = expanded ? 68 : 37
      if expanded {
        place(replaceAll, width: english ? 77 : 70, y: actions)
        place(replace, width: english ? 59 : 50, y: actions)
      }
      place(next, width: side, y: actions)
      place(previous, width: side, y: actions)
      count.frame = .init(x: inset, y: actions + 4, width: max(1, right - inset), height: 16)
      return
    }
    place(next, width: side, y: 7)
    place(previous, width: side, y: 7)
    place(count, width: narrow ? 43 : min(110, max(55, count.intrinsicContentSize.width + 8)), y: 11, height: 16)
    place(matchCase, width: 29, y: 7)
    disclosure.frame = .init(x: inset, y: 7, width: side, height: 24)
    scope.isHidden = bounds.width < 455
    scope.frame = .init(x: disclosure.frame.maxX, y: 11, width: english ? 59 : 40, height: 16)
    let start = (scope.isHidden ? disclosure : scope).frame.maxX + gap
    query.frame = .init(x: start, y: 7, width: max(1, right - start), height: 24)
    right = bounds.width - inset
    place(replaceAll, width: english ? 83 : 70, y: 38)
    place(replace, width: english ? 66 : 50, y: 38)
    let left = narrow ? inset : start
    replacement.frame = .init(x: left, y: 38, width: max(1, right - left), height: 24)
  }

  private func setExpanded(_ value: Bool) {
    expanded = value
    for view in [replacement, replace, replaceAll] as [NSView] { view.isHidden = !value }
    setEditorWidth(superview?.bounds.width ?? 0)
    refreshLanguage()
    needsLayout = true
    window?.contentView?.layoutSubtreeIfNeeded()
  }

  private func seed(_ app: NativeApp, session: Session, preferSelection: Bool) -> String {
    if app.searchSidebar.input.currentEditor() != nil { return app.searchSidebar.input.stringValue }
    if !preferSelection && self.session === session && !query.stringValue.isEmpty { return query.stringValue }
    if let text = app.focused, app.window.firstResponder === text, text.selectedRange().length > 0 {
      let value = (text.string as NSString).substring(with: text.selectedRange())
      if DocumentFindMatches.isSingleLine(value) { return value }
    }
    if self.session === session && !query.stringValue.isEmpty { return query.stringValue }
    return session.searchQuery
  }

  func present(replace: Bool, backwards: Bool = false) {
    guard let app = owner, app.canFindInDocument, let current = app.current else { return }
    let initial = seed(app, session: current, preferSelection: replace)
    let selection = app.selection()
    if session !== current { replacement.stringValue = "" }
    session = current
    query.stringValue = initial
    isHidden = false
    setExpanded(replace)
    if replace || initial.isEmpty {
      window?.makeFirstResponder(query)
      query.selectText(nil)
    }
    if !valid { scanNow() }
    if replace {
      showPreview()
    } else if !initial.isEmpty {
      navigate(backwards: backwards, from: selection)
      if hitCount == 0 { window?.makeFirstResponder(query); query.selectText(nil) }
    }
  }

  func dismiss() {
    guard !isHidden else { return }
    pending?.cancel()
    pending = nil
    clearPreview()
    if ownsField { window?.makeFirstResponder(nil) }
    isHidden = true
    barHeight?.constant = 0
    matches = nil
    index = nil
    revision = nil
  }

  @objc private func done() {
    let target = ownsField && valid ? activeHit : nil
    dismiss()
    if let target { owner?.restoreSelection(.init(path: target.path, range: target.range)) }
    else if let editor = owner?.editorInputTarget { window?.makeFirstResponder(editor) }
  }
  @objc private func toggleReplace() {
    if expanded && replacement.currentEditor() != nil { window?.makeFirstResponder(query) }
    setExpanded(!expanded)
    if expanded { window?.makeFirstResponder(replacement) }
  }
  @objc private func caseChanged() { refreshQuery() }
  @objc private func back() { step(backwards: true) }
  @objc private func forward() { step(backwards: false) }
  @objc private func replaceOne() { apply(all: false) }
  @objc private func replaceEverywhere() { apply(all: true) }

  func handleKey(_ event: NSEvent) -> Bool {
    guard !isHidden, event.type == .keyDown, let app = owner,
      app.current === session, app.canFindInDocument,
      event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
    let shift = event.modifierFlags.contains(.shift)
    if event.keyCode == 53 && (ownsField || window?.firstResponder is BlockTextView
      || (window?.firstResponder as? NSView)?.isDescendant(of: self) == true) {
      done()
      return true
    }
    guard ownsField else { return false }
    switch event.keyCode {
    case 36, 76:
      if replacement.currentEditor() != nil {
        if !event.isARepeat { apply(all: false) }
      } else { step(backwards: shift) }
      return true
    case 48:
      if !shift, query.currentEditor() != nil, replacement.isEnabled {
        if !expanded { setExpanded(true) }
        return window?.makeFirstResponder(replacement) == true
      }
      if shift, replacement.currentEditor() != nil {
        return window?.makeFirstResponder(query) == true
      }
      // Leave the field pair at either end, including a read-only note
      // where the replacement field is disabled. Keep the bar available.
      if let hit = activeHit, valid {
        app.restoreSelection(.init(path: hit.path, range: hit.range))
        return !ownsField
      }
      guard let editor = app.editorInputTarget else { return false }
      return window?.makeFirstResponder(editor) == true
    default: return false
    }
  }

  func controlTextDidChange(_ notification: Notification) {
    guard !isHidden else { return }
    if notification.object as? NSTextField === query { refreshQuery() }
    else { updateControls() }
  }

  func documentChanged() {
    guard !applying, !isHidden else { return }
    guard let session, session === owner?.current else {
      dismiss()
      self.session = nil
      query.stringValue = ""
      replacement.stringValue = ""
      return
    }
    if session.searchRevision != revision { refreshQuery() }
    else { updateControls() }
  }

  private var valid: Bool {
    guard !isHidden, let session, session === owner?.current, !applying,
      pending == nil, revision == session.searchRevision, let matches else { return false }
    return matches.query.utf8.elementsEqual(query.stringValue.utf8) && matches.caseSensitive == sensitive
  }

  private func updateControls(message: String? = nil) {
    let navigable = valid && index != nil
    let readOnly = session?.store.warning != nil
    previous.isEnabled = navigable
    next.isEnabled = navigable
    replace.isEnabled = navigable && !readOnly && owner?.canFindInDocument == true
      && DocumentFindMatches.isSingleLine(replacement.stringValue)
    replaceAll.isEnabled = replace.isEnabled
    replacement.isEnabled = !readOnly
    let status: String
    if let message { status = message }
    else if pending != nil { status = "…" }
    else if query.stringValue.isEmpty { status = "" }
    else if let index { status = "\(index + 1) / \(hitCount)" }
    else { status = english ? "No matches" : "无匹配" }
    count.stringValue = status
    count.toolTip = status
    count.setAccessibilityLabel(status)
    if readOnly { replacement.placeholderString = english ? "Read-only note" : "只读文档" }
    needsLayout = true
  }

  func refreshQuery() {
    pending?.cancel()
    pending = nil
    matches = nil
    index = nil
    clearPreview()
    guard let session, !isHidden, session === owner?.current else { return }
    let request = SearchRequest()
    let query = query.stringValue, sensitive = sensitive
    let document = session.document, version = session.searchRevision
    revision = version
    guard !query.isEmpty else { updateControls(); return }
    pending = request
    updateControls()
    queue.asyncAfter(deadline: .now() + 0.075) { [weak self, weak session] in
      guard !request.cancelled else { return }
      let result = DocumentFindMatches(document: document, query: query, caseSensitive: sensitive,
        cancelled: { request.cancelled })
      DispatchQueue.main.async { [weak self, weak session] in
        guard let self, let session, self.session === session, self.owner?.current === session,
          self.pending === request, !request.cancelled, !self.isHidden, version == session.searchRevision else { return }
        self.accept(result)
        self.showPreview()
      }
    }
  }

  private func scanNow() {
    guard let session, session === owner?.current else { return }
    pending?.cancel()
    revision = session.searchRevision
    accept(DocumentFindMatches(document: session.document, query: query.stringValue, caseSensitive: sensitive))
  }

  private func accept(_ result: DocumentFindMatches) {
    pending = nil
    matches = result
    let cursor = owner?.selection()
    index = result.position(path: cursor?.path ?? [], offset: cursor?.range.location ?? 0)
    updateControls()
  }

  private func clearPreview() {
    if owner?.documentSelection == nil {
      for text in highlighted.allObjects {
        text.layoutManager?.removeTemporaryAttribute(.backgroundColor,
          forCharacterRange: .init(location: 0, length: text.string.utf16.count))
      }
    }
    highlighted.removeAllObjects()
    if let preview, NSMaxRange(previewRange) <= preview.string.utf16.count {
      preview.layoutManager?.removeTemporaryAttribute(.underlineStyle, forCharacterRange: previewRange)
      preview.layoutManager?.removeTemporaryAttribute(.underlineColor, forCharacterRange: previewRange)
    }
    preview = nil
  }

  // Only decorate nearby mounted TextKit views. No text-storage edits, no
  // offscreen page creation and bounded work even for a common one-letter term.
  private func markNearby() {
    guard let owner, let index, let matches else { return }
    var mounted: [[Int]: BlockTextView] = [:]
    for text in owner.textViews { mounted[text.nodePath] = text }
    for i in max(0, index - 80)..<min(index + 81, matches.hits.count) {
      let hit = matches.hits[i]
      guard let text = mounted[hit.path], NSMaxRange(hit.range) <= text.string.utf16.count,
        let layout = text.layoutManager else { continue }
      highlighted.add(text)
      layout.addTemporaryAttribute(.backgroundColor,
        value: NSColor.systemYellow.withAlphaComponent(i == index ? 0.48 : 0.22), forCharacterRange: hit.range)
      if i == index {
        preview = text
        previewRange = hit.range
        layout.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, forCharacterRange: hit.range)
        layout.addTemporaryAttribute(.underlineColor, value: NSColor.systemOrange, forCharacterRange: hit.range)
      }
    }
  }

  private func showPreview() {
    clearPreview()
    guard valid, ownsField, let hit = activeHit, let owner, owner.canFindInDocument else { return }
    owner.ensureParagraph(at: hit.path)
    guard let text = owner.textViews.first(where: { $0.nodePath == hit.path }),
      NSMaxRange(hit.range) <= text.string.utf16.count else { return }
    owner.clearDocumentSelection()
    markNearby()
    text.scrollRangeToVisible(hit.range)
  }

  func step(backwards: Bool) {
    guard let owner, owner.canFindInDocument else { return }
    if isHidden { present(replace: false, backwards: backwards); return }
    guard owner.current === session else { dismiss(); return }
    if !valid { scanNow() }
    guard valid, let current = index else { return }
    if ownsField {
      index = (current + (backwards ? -1 : 1) + hitCount) % hitCount
      updateControls()
      showPreview()
    } else {
      navigate(backwards: backwards, from: owner.selection())
    }
  }

  private func navigate(backwards: Bool, from selection: EditorSelection?) {
    clearPreview()
    guard valid, let matches else { return }
    if let selection {
      index = matches.position(path: selection.path,
        offset: backwards ? selection.range.location : NSMaxRange(selection.range), backwards: backwards)
    } else {
      index = hitCount == 0 ? nil : (backwards ? hitCount - 1 : 0)
    }
    if let hit = activeHit { owner?.restoreSelection(.init(path: hit.path, range: hit.range)) }
    markNearby()
    updateControls()
  }

  func apply(all: Bool) {
    guard expanded, valid, let owner, owner.canFindInDocument, let session,
      session.store.warning == nil, let matches, var index, var hit = activeHit else { return }
    if !all, !ownsField, let cursor = owner.selection() {
      // The user can move the caret while the bar stays open. Do not edit
      // the old match when the editor selection points somewhere else.
      guard let exact = matches.position(path: cursor.path, offset: cursor.range.location),
        matches.hits[exact] == DocumentFindMatches.Hit(path: cursor.path, range: cursor.range)
      else { navigate(backwards: false, from: cursor); return }
      index = exact
      hit = matches.hits[exact]
    }
    let value = replacement.stringValue
    let first = all ? matches.hits[0] : hit
    let target = all ? nil : index
    let request = SearchRequest()
    func prepare() -> Prepared {
      Result {
        let result = try matches.replacing(target, with: value)
        try request.checkCancellation()
        let page = DocumentFindMatches(document: result.document, query: matches.query,
          caseSensitive: matches.caseSensitive, cancelled: { request.cancelled })
        return (page, result.count)
      }
    }
    if matches.hits.count > 2000 || matches.document.children.count > 2000 {
      pending = request
      updateControls()
      let selection = owner.selection()
      queue.async { [weak self] in
        let prepared = prepare()
        DispatchQueue.main.async { [weak self] in
          guard let self, self.pending === request, !request.cancelled else { return }
          self.pending = nil
          self.updateControls()
          guard self.owner?.selection() == selection else { return }
          self.commit(prepared, all: all, first: first, value: value)
        }
      }
    } else {
      commit(prepare(), all: all, first: first, value: value)
    }
  }

  private typealias Prepared = Result<(DocumentFindMatches, Int), Error>
  private func commit(_ result: Prepared, all: Bool, first: DocumentFindMatches.Hit, value: String) {
    guard valid, expanded, let owner, let session, session === owner.current, owner.canFindInDocument,
      session.store.warning == nil, replacement.stringValue.utf8.elementsEqual(value.utf8) else { return }
    do {
      let (page, changed) = try result.get()
      guard changed > 0 else { step(backwards: false); return }
      let inserted = NSRange(location: first.range.location, length: value.utf16.count)
      let before = owner.selection()
      clearPreview()
      applying = true
      // Treat the replacement as literal content, not as freshly typed
      // Markdown. A single change owns undo, autosave and draft recovery.
      owner.change(page.document, session: session, rerender: true,
        afterSelection: .init(path: first.path, range: inserted), undoSelection: before, normalizedTyping: true)
      applying = false
      guard session === owner.current else { dismiss(); return }
      if session.document == page.document {
        revision = session.searchRevision
        accept(page)
      } else { scanNow() }
      if all {
        updateControls(message: english ? "Replaced \(changed)" : "已替换 \(changed) 处")
      } else {
        navigate(backwards: false, from: .init(path: first.path, range: inserted))
      }
    } catch DocumentFindMatches.Failure.invalidLink {
      updateControls(message: english ? "Invalid link label" : "链接文字无效")
    } catch DocumentFindMatches.Failure.tooLarge {
      updateControls(message: english ? "Too much text" : "替换内容过大")
    } catch {
      updateControls(message: english ? "One line only" : "仅支持单行")
    }
  }
}

extension NativeApp {
  var canFindInDocument: Bool {
    guard let window, !rendererClosed, current != nil, calendarWorkspace == nil, window.attachedSheet == nil,
      NSApp.keyWindow == nil || NSApp.keyWindow === window, pendingComposition == nil,
      focused?.hasMarkedText() != true, (window.firstResponder as? NSTextView)?.hasMarkedText() != true
    else { return false }
    return activeFieldEditor == nil || documentFind.ownsField || searchSidebar.input.currentEditor() != nil
  }
  @objc func showDocumentReplace() { documentFind.present(replace: true) }
  @objc func findNextInDocument() { documentFind.step(backwards: false) }
  @objc func findPreviousInDocument() { documentFind.step(backwards: true) }
}
