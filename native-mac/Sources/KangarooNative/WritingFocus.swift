import AppKit
import KangarooCore

/// A temporary presentation of the current tab. No layout preferences are
/// changed. The existing text views, history and marked text stay in place.
final class WritingFocus {
  let left: Bool
  let right: DetailPanel?
  let toolbarHidden: Bool
  let controls = NSStackView()
  let size = NSTextField(labelWithString: "")
  let leave = NSButton()
  private let widthLimit: NSLayoutConstraint
  private var request: SearchRequest?
  private var tab: String?
  private var revision: UInt64?
  private var count: Int?
  private let worker = DispatchQueue(label: "Kangaroo.writing.count", qos: .utility)

  init(_ app: NativeApp) {
    left = app.navigationExpanded
    right = app.visibleDetailPanel
    toolbarHidden = app.formatScroll?.isHidden == true
    widthLimit = app.editorPage.widthAnchor.constraint(lessThanOrEqualToConstant: 760)
    widthLimit.priority = .init(999)
    widthLimit.isActive = true
    controls.orientation = .horizontal
    controls.alignment = .centerY
    controls.spacing = 14
    controls.edgeInsets = .init(top: 0, left: 8, bottom: 0, right: 6)
    size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    size.textColor = NativeTheme.color("text-soft")
    size.lineBreakMode = .byTruncatingTail
    leave.bezelStyle = .rounded
    leave.controlSize = .small
    leave.target = app
    leave.action = #selector(NativeApp.toggleWritingFocus)
    leave.image = NSImage(systemSymbolName: "arrow.down.right.and.arrow.up.left", accessibilityDescription: nil)
    leave.imagePosition = .imageLeading
    controls.addArrangedSubview(size)
    controls.addArrangedSubview(leave)
    let bar = (app.editorTopBar as? WindowLayoutHost)?.content as? NSStackView
    bar?.addArrangedSubview(controls)
    update(app.current)
  }

  func finish() {
    request?.cancel()
    widthLimit.isActive = false
    controls.removeFromSuperview()
  }

  private func display() {
    let en = NativeLanguage.current == "en"
    leave.title = en ? "Exit Focus" : "退出专注"
    leave.toolTip = leave.title + " (⇧⌘D)"
    size.toolTip = en ? "Text characters, excluding whitespace" : "正文字符数，不计空白"
    size.stringValue = count.map { en ? "\($0.formatted()) characters" : "\($0.formatted()) 字" } ?? ""
    size.textColor = NativeTheme.color("text-soft")
  }

  func update(_ session: Session?) {
    guard let session else { return }
    if tab == session.tabID && revision == session.searchRevision { display(); return }
    if tab != session.tabID { count = nil }
    display()
    tab = session.tabID
    revision = session.searchRevision
    request?.cancel()
    let token = SearchRequest()
    request = token
    // Capture the document only after the pause. Retaining one snapshot for
    // each keystroke would keep old copies of large paragraphs alive.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak session] in
      guard !token.cancelled, let self, let session, self.revision == session.searchRevision else { return }
      let document = session.document
      self.worker.async { [weak self] in
        var total = 0
        func visit(_ node: JSONValue) {
          guard !token.cancelled else { return }
          if node.type == "text" {
            for character in node["text"].string where !character.isWhitespace { total += 1 }
          } else {
            for child in node.children { visit(child) }
          }
        }
        visit(document)
        let result = total
        DispatchQueue.main.async { [weak self] in
          guard !token.cancelled else { return }
          self?.count = result
          self?.display()
        }
      }
    }
  }
}

extension NativeApp {
  var canToggleWritingFocus: Bool {
    current != nil && calendarWorkspace == nil && window?.attachedSheet == nil &&
      !rendererClosed && (NSApp.keyWindow == window || NSApp.keyWindow == nil) &&
      activeFieldEditor == nil && pendingComposition == nil && focused?.hasMarkedText() != true
  }
  @objc func toggleWritingFocus() {
    if writingFocus != nil { endWritingFocus(); return }
    guard canToggleWritingFocus else { return }
    formatPopover?.close()
    outline.dismiss()
    let layout = WritingFocus(self)
    writingFocus = layout
    if layout.left {
      searchSidebar.suspendSearch()
      documentSplit.hideWorkspace()
    }
    if let pane = layout.right { toggleDetailPanel(pane, persist: false) }
    formatScroll?.isHidden = true
    formatWidth.constant = 0
    navigationChrome?.isHidden = true
    rightRail?.isHidden = true
    outline.isHidden = true
    updatePaneButtons()
    editorLeading.constant = -navigationWidth.constant
    editorTrailing.constant = 36
    applyWritingLayout()
  }
  func endWritingFocus() {
    guard let layout = writingFocus else { return }
    writingFocus = nil
    layout.finish()
    editorLeading.constant = 0
    editorTrailing.constant = 0
    navigationChrome?.isHidden = false
    rightRail?.isHidden = false
    outline.isHidden = false
    if layout.left {
      showWorkspacePane()
      if !searchSidebar.view.isHidden { searchSidebar.schedule(immediate: true) }
    }
    if let pane = layout.right, visibleDetailPanel != pane { toggleDetailPanel(pane, persist: false) }
    formatScroll?.isHidden = layout.toolbarHidden
    formatWidth.constant = current == nil || layout.toolbarHidden ? 0 : 36
    updatePaneButtons()
    applyWritingLayout()
  }
  private func applyWritingLayout() {
    window.contentView?.layoutSubtreeIfNeeded()
    documentSplit.layoutPanes()
    window.contentView?.layoutSubtreeIfNeeded()
    if let focused, window.firstResponder === focused {
      focused.scrollRangeToVisible(focused.selectedRange())
    }
    revealCurrentTab()
  }
}
