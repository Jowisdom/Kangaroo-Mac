import AppKit
import KangarooCore

extension NativeApp {
  static let backgroundKey = "calendarBackground"

  func setCalendarBackground(_ enabled: Bool) {
    if enabled && calendarStatusItem == nil {
      let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      guard let button = status.button else {
        NSStatusBar.system.removeStatusItem(status)
        show(BundleFailure("无法启用后台提醒。")); return
      }
      var art = Bundle.main.url(forResource: "kangarooicon", withExtension: "png")
      #if !KANGAROO_DISTRIBUTION
      if art == nil {
        art = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
          .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/kangarooicon.png")
      }
      #endif
      let icon = art.flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage.copy() as? NSImage
      icon?.size = .init(width: 16,height: 16); icon?.isTemplate = false
      button.image = icon; button.toolTip = NativeLanguage.text("Kangaroo · 后台提醒")
      button.target = self; button.action = #selector(statusItemClicked)
      button.sendAction(on: [.leftMouseUp,.rightMouseUp])
      let menu = NSMenu()
      for (title,selector) in [("打开 Kangaroo",#selector(showFromStatusItem)),("退出 Kangaroo",#selector(quitFromStatusItem))] {
        menu.addItem(withTitle: NativeLanguage.text(title),action: selector,keyEquivalent: "").target = self
      }
      calendarStatusMenu = menu; calendarStatusItem = status
    } else if !enabled, let item = calendarStatusItem {
      NSStatusBar.system.removeStatusItem(item); calendarStatusItem = nil; calendarStatusMenu = nil
    }
    todoPreferences.set(enabled,forKey: Self.backgroundKey)
    calendarWorkspace?.updateReminders()
  }
  @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
    if NSApp.currentEvent?.type != .rightMouseUp { showFromStatusItem() }
    calendarStatusMenu?.popUp(positioning: nil,at: .init(x: 0,y: sender.bounds.maxY),in: sender)
  }
  @objc func showFromStatusItem() { _ = revealAppWindow() }
  @objc func quitFromStatusItem() { NSApp.terminate(nil) }

  @discardableResult func revealAppWindow() -> NativeApp {
    if rendererClosed {
      let next = NativeApp()
      NativeApp.processHost = next; NSApp.delegate = next
      next.todoPreferences = todoPreferences
      next.recentlyClosedTabs = recentlyClosedTabs
      next.launchWindow()
      return next
    }
    if window?.isMiniaturized == true { window.deminiaturize(nil) }
    window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    return self
  }
  func applicationShouldHandleReopen(_ sender: NSApplication,hasVisibleWindows flag: Bool) -> Bool {
    _ = revealAppWindow(); return false
  }
}
