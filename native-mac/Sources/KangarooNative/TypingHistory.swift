import AppKit
import KangarooCore

struct TypingHistoryStep {
  let session: ObjectIdentifier
  let path: [Int]
  let range: NSRange
  let time: TimeInterval
  let document: JSONValue

  func canJoin(_ session: Session, path: [Int], replacing range: NSRange, now: TimeInterval, interval: TimeInterval = 0.5) -> Bool {
    self.session == ObjectIdentifier(session) && self.path == path && document == session.document &&
      now - time < interval && self.range.location <= NSMaxRange(range) && range.location <= NSMaxRange(self.range) &&
      session.undo.canUndo && session.undo.isUndoRegistrationEnabled
  }
}

extension NativeApp {
  func changeTypedText(_ document: JSONValue, in session: Session, text: BlockTextView) {
    let path = text.nodePath
    let original = session.document
    guard let replaced = pendingReplacementRange, original != document else {
      change(document, session: session, rerender: false, undoSelection: pendingTypingSelection,
        historyTextPath: path, normalizedTyping: true)
      return
    }
    let time = ProcessInfo.processInfo.systemUptime
    let length = DocumentModel.contentSize(document.node(at: path)) - DocumentModel.contentSize(original.node(at: path)) + replaced.length
    let grouped = lastTypingStep?.canJoin(session, path: path, replacing: replaced, now: time) == true
    if grouped { session.undo.disableUndoRegistration() }
    // textDidChange has already normalized the only modified block.
    change(document, session: session, rerender: false, undoSelection: pendingTypingSelection,
      historyTextPath: path, normalizedTyping: true)
    if grouped { session.undo.enableUndoRegistration() }
    lastTypingStep = TypingHistoryStep(session: ObjectIdentifier(session), path: path,
      range: NSRange(location: replaced.location, length: max(0, length)), time: time, document: session.document)
  }

  // Undoing a local typing step only replaces that block's text storage. All surrounding
  // media views retain their thumbnails, playback state and position.
  func restoreHistoryText(at path: [Int], previous: JSONValue, session: Session) -> Bool {
    guard session === current, let text = textViews.first(where: { $0.nodePath == path }),
      !text.hasMarkedText() else { return false }
    let node = session.document.node(at: path)
    guard DocumentModel.isTextBlock(node), previous.node(at: path).type == node.type else { return false }
    var expected = previous
    expected.replace(at: path, with: node)
    guard expected == session.document else { return false }
    text.textStorage?.setAttributedString(text.renderedText(node))
    text.invalidateIntrinsicContentSize()
    if text.inlineDateButton != nil { text.needsLayout = true }
    if let table = text.enclosingScrollView as? NativeTableScrollView { table.needsLayout = true }
    refreshTitle()
    updateOutline()
    searchSidebar.documentChanged()
    return true
  }
}
