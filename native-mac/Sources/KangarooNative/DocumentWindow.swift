import AppKit
import KangarooCore

final class DocumentWindow: NSWindow {
  weak var titleStrip: NSView?
  private(set) var lastInteraction: TimeInterval = 0

  // A full-size content view shares the top strip with AppKit's standard controls.
  // The calendar hides the tab bar but leaves the same strip for window gestures.
  func isTitleBackground(_ point: NSPoint) -> Bool {
    guard let bar = titleStrip, let root = contentView, attachedSheet == nil,
      bar.bounds.contains(bar.convert(point, from: nil)) else { return false }
    for kind in [ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      if let button = standardWindowButton(kind), !button.isHiddenOrHasHiddenAncestor,
        button.bounds.contains(button.convert(point, from: nil)) { return false }
    }
    var hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
    while let view = hit, view !== root {
      if view is NSControl || view is NSTextView { return false }
      if view === bar { return true }
      hit = view.superview
    }
    return bar.isHidden || hit === root
  }

  override func resignKey() {
    super.resignKey()
    (delegate as? NativeApp)?.outline.windowResignedKey()
  }

  override func sendEvent(_ event: NSEvent) {
    if let app = delegate as? NativeApp {
      if app.outline.handleWindowEvent(event) { return }
      if event.type == .keyDown, app.cycleEditorRegion(event) || app.documentFind.handleKey(event) { return }
    }
    switch event.type {
    case .keyDown, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel:
      lastInteraction = ProcessInfo.processInfo.systemUptime
    default: break
    }
    if event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
      isTitleBackground(event.locationInWindow) {
      if event.clickCount == 2 {
        if !styleMask.contains(.fullScreen) { zoom(nil) }
        return
      }
      if event.clickCount == 1 && !styleMask.contains(.fullScreen) {
        performDrag(with: event)
        return
      }
    }
    super.sendEvent(event)
  }
}
