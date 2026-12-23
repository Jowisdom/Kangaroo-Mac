import AppKit

/// A filesystem action can fail (for example, another app took its old filename).
/// Restore its position in the history instead of consuming the user's retry.
final class SessionUndoManager: UndoManager {
  private var repairByRedo: Bool?
  override func undo() {
    super.undo()
    repairIfNeeded()
  }
  override func redo() {
    super.redo()
    repairIfNeeded()
  }
  func retainFailedAction(name: String, retry: @escaping () -> Void) {
    guard isUndoing || isRedoing else { return }
    let wasUndoing = isUndoing
    registerUndo(withTarget: self) { manager in
      manager.registerUndo(withTarget: manager) { _ in retry() }
      manager.setActionName(name)
    }
    setActionName(name)
    repairByRedo = wasUndoing
  }
  private func repairIfNeeded() {
    guard let redo = repairByRedo else { return }
    repairByRedo = nil
    if redo { super.redo() } else { super.undo() }
  }
}
