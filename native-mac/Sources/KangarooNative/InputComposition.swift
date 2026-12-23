import AppKit
import KangarooCore

struct InputComposition {
  let session: Session
  let original: JSONValue
  let selection: EditorSelection?
}

extension NativeApp {
  @discardableResult func cancelComposition() -> Bool {
    guard let snapshot = pendingComposition, snapshot.session === current else { return false }
    pendingComposition = nil
    pendingTypingSelection = nil
    snapshot.session.document = snapshot.original
    renderKeepingViewport(selection: snapshot.selection)
    scheduleAutomaticSave(snapshot.session)
    return true
  }
  /// Keep marked text in NSTextStorage. Commit the document transaction only when
  /// composition finishes, including the removal of a preceding cross-block selection.
  func beginComposition(_ text: BlockTextView) -> BlockTextView? {
    guard pendingComposition == nil, let session = current, text.isEditable else { return nil }
    cancelAutomaticSaveTimer(for: session)
    let snapshot = InputComposition(
      session: session, original: session.document, selection: selection())
    if let range = documentSelection {
      do {
        let document = try DocumentModel.replaceText(
          session.document, from: range.from, to: range.to, text: "")
        pendingComposition = snapshot
        session.document = document
        let destination = point(for: range.from)
        let anchor = paragraphEditAnchor(before: snapshot.selection, after: destination,
          previous: snapshot.original, document: document)
        render()
        if let anchor { restoreParagraphAnchor(anchor, selection: destination) }
        else { restoreSelection(destination) }
        return focused
      } catch {
        show(error)
        return nil
      }
    }
    pendingComposition = snapshot
    return nil
  }
  func finishComposition(_ text: BlockTextView) {
    guard pendingComposition != nil, !text.hasMarkedText() else { return }
    textDidChange(Notification(name: NSText.didChangeNotification, object: text))
    if let session = current { scheduleAutomaticSave(session) }
  }
}
