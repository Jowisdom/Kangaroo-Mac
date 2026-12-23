import AppKit
import KangarooCore

extension NativeApp {
  @discardableResult func performTableTab(backward: Bool) -> Bool {
    guard focused?.hasMarkedText() != true, let session = current, let model = modelSelection(),
      TableStructureEditing.canApply(session.document, selection: model, action: "delete") else { return false }
    do {
      let before = selection()
      let edited = try TableStructureEditing.tab(session.document, selection: model,
        backward: backward, editable: session.store.warning == nil)
      let after = try editorSelection(edited.selection, in: edited.document)
      if edited.document != session.document {
        change(edited.document, session: session, rerender: true, afterSelection: after, undoSelection: before)
      } else { restoreSelection(after) }
      if !edited.accepted {
        if !backward, let handle = tableResizeHandles.first { window.makeFirstResponder(handle) }
        else { advanceFocusPastEditor(backward: backward) }
      }
      return true
    } catch { show(error); return true }
  }
  func advanceFocusPastEditor(backward: Bool) {
    let left: NSView?
    if !navigationExpanded { left = navigationCollapseButton }
    else if searchSidebar.view.isHidden {
      if let retry = workspaceRetryButton { left = retry }
      else { left = workspace == nil ? workspaceOpenButton : workspaceHeaderButtons.last }
    }
    else { left = searchSidebar.scope.isEnabled ? searchSidebar.scope : searchSidebar.input }
    let adjacent: NSView? = backward ? left : (enabledFormatButtons.first ?? firstDetailFocusStop)
    if let adjacent, !adjacent.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(adjacent) {
      adjacent.scrollToVisible(adjacent.bounds)
      return
    }
    window.recalculateKeyViewLoop()
    let origin = (window.firstResponder as? NSView) ?? focused ?? editorScroll
    var view: NSView? = origin
    var seen = Set<ObjectIdentifier>()
    while let current = view, seen.insert(ObjectIdentifier(current)).inserted {
      view = backward ? current.previousKeyView : current.nextKeyView
      guard let candidate = view, candidate !== origin else { break }
      guard candidate.window === window, !candidate.isDescendant(of: editorScroll),
        !candidate.isHiddenOrHasHiddenAncestor, candidate.acceptsFirstResponder,
        (candidate as? NSControl)?.isEnabled != false else { continue }
      if window.makeFirstResponder(candidate) { return }
    }
    // Tool buttons remain an explicit keyboard target when system full keyboard
    // access omits buttons from the automatic key-view loop.
    if let button = formatButtons["table"], window.makeFirstResponder(button) { return }
    window.makeFirstResponder(nil)
  }
}
