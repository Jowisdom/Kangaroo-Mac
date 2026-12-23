import AppKit
import KangarooCore

extension NativeApp {
  func helpAndRecentsChecks() throws {
    let oldLanguage = NativeLanguage.current, oldRoot = draftRecoveryRoot, history = recentlyClosedTabs
    let original = current, caret = selection()
    defer {
      helpPanel?.close()
      helpPanel = nil
      draftRecoveryRoot = oldRoot
      recentlyClosedTabs = history
      NativeLanguage.current = oldLanguage
      buildMenu()
      window.makeKeyAndOrderFront(nil)
      restoreSelection(caret)
    }
    guard let original else { throw BundleFailure("Missing test document") }
    let undoProbe = NSObject()
    original.undo.beginUndoGrouping()
    original.undo.registerUndo(withTarget: undoProbe) { _ in }
    original.undo.endUndoGrouping()
    defer { original.undo.removeAllActions(withTarget: undoProbe) }
    let root = original.store.url.deletingLastPathComponent()
    draftRecoveryRoot = root.appendingPathComponent("Drafts")
    for language in ["zh", "en"] {
      let en = language == "en"
      NativeLanguage.current = language
      buildMenu()
      guard let help = NSApp.helpMenu, help.title == (en ? "Help" : "帮助"),
        help.items.contains(where: { $0.action == #selector(showNativeHelp) && $0.keyEquivalent == "?" }),
        let file = NSApp.mainMenu?.item(withTitle: en ? "File" : "文件")?.submenu,
        let recent = file.item(withTitle: en ? "Open Recent" : "打开最近使用的文档")?.submenu else {
        throw BundleFailure("Missing Help or Open Recent menu in " + language)
      }
      guard file.item(withTitle: en ? "Version History" : "版本历史") == nil,
        file.items.contains(where: { $0.action == #selector(reviewSaveConflict) }) else {
        throw BundleFailure("Unexpected file menu for saved notes in " + language)
      }
      let other = root.appendingPathComponent("第二份/" + original.store.url.lastPathComponent)
      populateRecents(recent, urls: [original.store.url, original.store.url, other,
        root.appendingPathComponent("回收站/旧.kangaroo"), root.appendingPathComponent("Drafts/hidden.kangaroo"),
        root.appendingPathComponent("plain.md"), root.appendingPathComponent("doc.pdf")])
      guard recent.items.count == 5, recent.items[0].title != recent.items[1].title,
        recent.items[2].title == "plain.md", recent.items.last?.action == #selector(clearDocumentHistory) else {
        throw BundleFailure("Recent documents exposed a private path or duplicate")
      }
      recentlyClosedTabs = [other]
      clearDocumentHistory()
      menuNeedsUpdate(recent)
      guard !canReopenClosedTab, recent.items.last?.isEnabled == false else { throw BundleFailure("Clear Menu") }
      let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
      guard let undo = items.first(where: { $0.action == #selector(undoEdit) }),
        let copy = items.first(where: { $0.action == #selector(NSText.copy(_:)) }),
        let close = file.items.first(where: { $0.action == #selector(closeCurrentTab) }),
        close.keyEquivalent == "w", validateMenuItem(undo) else { throw BundleFailure("Missing editor actions") }
      showNativeHelp()
      guard let panel = helpPanel, let view = panel.window?.contentView, panel.content.string.contains("⇧ ⌘ T")
      else { throw BundleFailure("Help shortcuts missing") }
      guard helpIsKeyWindow, !validateMenuItem(undo), validateMenuItem(close),
        close.title == (en ? "Close Help" : "关闭帮助") else { throw BundleFailure("Help menu focus") }
      try mediaScreenshot(view, path: "/private/tmp/kangaroo-native-help-" + language + ".png")
      showRecoveryHelp()
      guard panel.content.string.contains(en ? "another app" : "其他应用") else { throw BundleFailure("Recovery help") }
      showSupportHelp()
      panel.copySystemInfo()
      let info = panel.diagnosticText
      guard info.split(separator: "\n").count == 3, info.contains(NativeRuntime.version), !info.contains("/"),
        !info.contains(original.store.url.lastPathComponent), panel.content.string.contains(info),
        NSPasteboard.editorClipboard.string(forType: .string) == info else { throw BundleFailure("Diagnostic privacy") }
      panel.window?.setContentSize(.init(width: 505, height: 355))
      view.layoutSubtreeIfNeeded()
      guard !panel.sections.hasAmbiguousLayout, panel.sections.visibleRect.width >= panel.sections.bounds.width - 1,
        panel.copyInfo.visibleRect.width >= panel.copyInfo.bounds.width - 1 else { throw BundleFailure("Help controls clipped") }
      try mediaScreenshot(view, path: "/private/tmp/kangaroo-native-support-" + language + ".png")
      guard panel.window?.makeFirstResponder(panel.content) == true else { throw BundleFailure("Help text focus") }
      panel.content.setSelectedRange(NSRange(location: 0, length: 1))
      // Inspect the real Copy target without writing to the system pasteboard.
      let copyTarget = NSApp.target(forAction: #selector(NSText.copy(_:)), to: copy.target, from: copy) as? NSTextView
      guard copyTarget === panel.content, !validateMenuItem(undo),
        let save = file.items.first(where: { $0.action == #selector(saveDocument) }),
        !validateMenuItem(save) else { throw BundleFailure("Help text leaked editor actions") }
      file.performActionForItem(at: file.index(of: close))
      guard panel.window?.isVisible == false, current === original, original.undo.canUndo
      else { throw BundleFailure("Close Help affected the document") }
      window.orderOut(nil)
      showNativeHelp()
      populateRecents(recent, urls: [original.store.url])
      recent.performActionForItem(at: 0)
      guard window.isVisible, NSApp.keyWindow === window, current === original, validateMenuItem(undo)
      else { throw BundleFailure("Open Recent did not activate the editor") }
      panel.close()
      helpPanel = nil
    }
    print("PASS offline help and recents, localized menus, narrow panel, history clearing and private diagnostics.")
  }
}
