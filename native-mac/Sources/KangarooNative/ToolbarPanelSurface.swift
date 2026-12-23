import AppKit

func toolbarPanelSurface() -> NSView {
  let panel = FlippedView()
  panel.wantsLayer = true
  panel.layer?.backgroundColor = NativeTheme.color("menu-bg").cgColor
  panel.layer?.borderWidth = 1
  panel.layer?.borderColor = NativeTheme.color("button-border").cgColor
  panel.layer?.cornerRadius = 10
  panel.layer?.shadowColor = NSColor.black.cgColor
  panel.layer?.shadowOpacity = 0.2
  panel.layer?.shadowRadius = 17
  panel.layer?.shadowOffset = CGSize(width: 0, height: -16)
  return panel
}

func openedToolbarPanelWithKeyboard(_ trigger: NSButton) -> Bool {
  switch NSApp.currentEvent?.type {
  case .leftMouseDown, .leftMouseUp: return false
  case .keyDown: return true
  default: return trigger.window?.firstResponder === trigger
  }
}
