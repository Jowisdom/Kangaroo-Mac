import AppKit

func windowMenuLanguage() -> String {
  let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
  if let url = support?.appendingPathComponent("Kangaroo/settings.json"),
    let data = try? Data(contentsOf: url),
    let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
    let language = settings["language"] as? String, !language.isEmpty { return language }
  return Locale.preferredLanguages.first ?? "zh"
}

extension NativeApp {
  private func fullScreenTitle(english: Bool) -> String {
    let active = window?.styleMask.contains(.fullScreen) == true
    if english { return active ? "Exit Full Screen" : "Enter Full Screen" }
    return active ? "退出全屏" : "进入全屏"
  }

  private func updateFullScreenTitle() {
    let menu = NSApp.mainMenu?.items.first { $0.identifier?.rawValue == "window-menu" }?.submenu
    let item = menu?.items.first { $0.action == #selector(NSWindow.toggleFullScreen(_:)) }
    item?.title = fullScreenTitle(english: NativeLanguage.current == "en")
  }

  func windowDidEnterFullScreen(_ notification: Notification) { updateFullScreenTitle() }
  func windowDidExitFullScreen(_ notification: Notification) { updateFullScreenTitle() }

  func nativeWindowMenu(language: String = windowMenuLanguage()) -> NSMenuItem {
    let english = language.lowercased().hasPrefix("en")
    let item = NSMenuItem(title: english ? "Window" : "窗口", action: nil, keyEquivalent: "")
    let menu = NSMenu(title: item.title)
    // The original keeps these commands available even with its last window minimized.
    menu.autoenablesItems = false
    item.identifier = .init("window-menu")
    item.submenu = menu
    menu.addItem(withTitle: english ? "Minimize" : "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    menu.addItem(withTitle: english ? "Zoom" : "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    let fullScreen = menu.addItem(withTitle: fullScreenTitle(english: english),
      action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
    fullScreen.keyEquivalentModifierMask = [.control, .command]
    menu.addItem(.separator())
    menu.addItem(withTitle: english ? "Bring All to Front" : "移到最前", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")

    // Existing editor tab shortcuts stay available while the menu shows native window actions.
    for (title, action, key, modifiers): (String, Selector, String, NSEvent.ModifierFlags) in [
      ("下一个标签页", #selector(nextTab), "]", [.command, .shift]),
      ("上一个标签页", #selector(previousTab), "[", [.command, .shift]),
      ("切换到下一个标签页", #selector(nextTab), "\t", [.control]),
      ("切换到上一个标签页", #selector(previousTab), "\t", [.control, .shift]),
    ] {
      let shortcut = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
      shortcut.target = self
      shortcut.keyEquivalentModifierMask = modifiers
      shortcut.isHidden = true
      shortcut.allowsKeyEquivalentWhenHidden = true
    }
    return item
  }
}
