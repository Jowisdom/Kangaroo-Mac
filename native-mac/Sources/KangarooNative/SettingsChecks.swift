import AppKit
import KangarooCore

extension NativeApp {
  func settingsChecks() throws {
    let suite = "KangarooSettings." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let store = try BundleStore.create(at: root.appendingPathComponent("界面.kangaroo"))
    let host = NativeApp()
    let oldLanguage = NativeLanguage.current, oldTheme = NativeTheme.current, appearance = NSApp.appearance
    host.todoPreferences = defaults
    host.outlinePreferences = defaults
    host.trashPreferences = defaults
    host.tabPreferences = defaults
    host.buildWindow()
    let window = host.window!
    defer {
      if let sheet = window.attachedSheet { window.endSheet(sheet) }
      window.orderOut(nil)
      host.stopCalendarReminders()
      host.stopPomodoroTicker()
      NativeLanguage.current = oldLanguage
      NativeTheme.current = oldTheme
      NSApp.appearance = appearance
      buildMenu()
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }
    window.setContentSize(NSSize(width: 1200, height: 800))
    window.makeKeyAndOrderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    guard let welcome = host.editorWelcome, welcome.create.action == #selector(newDocument),
      welcome.folder.action == #selector(openWorkspace), welcome.document.action == #selector(openDocument),
      welcome.document.frame.maxX < welcome.folder.frame.minX else {
      throw BundleFailure("Missing wide welcome page actions")
    }
    try mediaScreenshot(welcome, path: "/private/tmp/kangaroo-native-welcome.png")
    func tab(to target: NSView?, back: Bool = false) throws {
      let chars = back ? "\u{19}" : "\t"
      guard let target,
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: back ? [.shift] : [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: 48)
      else { throw BundleFailure("Welcome: missing Tab target or event") }
      window.sendEvent(event)
      guard window.firstResponder === target else {
        throw BundleFailure("Welcome: Tab should focus \(target), got \(String(describing: window.firstResponder))")
      }
    }
    window.makeFirstResponder(host.workspaceOpenButton)
    try tab(to: welcome.create)
    try tab(to: welcome.document)
    try tab(to: welcome.folder)
    try tab(to: host.rightRail?.buttons.first)
    try tab(to: welcome.folder, back: true)
    try tab(to: welcome.document, back: true)
    try tab(to: welcome.create, back: true)
    try tab(to: host.workspaceOpenButton, back: true)
    host.showSearch()
    try tab(to: welcome.create)
    host.hideSearch()
    guard window.makeFirstResponder(welcome.create),
      let welcomeDown = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        characters: "\u{f701}", charactersIgnoringModifiers: "\u{f701}", isARepeat: false, keyCode: 125)
    else { throw BundleFailure("Welcome actions must be keyboard accessible") }
    welcome.create.keyDown(with: welcomeDown)
    guard window.firstResponder === welcome.document && welcome.document.showsKeyboardFocus else {
      throw BundleFailure("Down must focus Open document")
    }
    welcome.document.keyDown(with: welcomeDown)
    guard window.firstResponder === welcome.folder && welcome.folder.showsKeyboardFocus &&
      welcome.folder.accessibilityHelp()?.contains("⇧⌘O") == true else {
      throw BundleFailure("Down must focus Open workspace and expose its keyboard shortcut")
    }
    host.setWorkspaceRoot(root)
    window.setContentSize(NSSize(width: 850, height: 550))
    host.toggleDetailPanel(.todo)
    window.contentView?.layoutSubtreeIfNeeded()
    guard let compact = host.editorWelcome, compact.folder.detail.contains(root.lastPathComponent),
      compact.document.frame.maxY < compact.folder.frame.minY else {
      throw BundleFailure("Missing compact welcome layout or workspace name")
    }
    guard host.workspaceHeading.frame.width >= 110, host.formatTools?.isHidden == true,
      host.workspaceHeaderButtons.allSatisfy({ $0.frame.minY > host.workspaceHeading.frame.maxY }) else {
      throw BundleFailure("Welcome page needs a readable header with a separate action row")
    }
    try mediaScreenshot(compact, path: "/private/tmp/kangaroo-native-welcome-narrow.png")
    host.showSearch()
    try tab(to: host.searchSidebar.scope)
    try tab(to: compact.create)
    try tab(to: host.searchSidebar.scope, back: true)
    host.hideSearch()
    do {
      let originalType = host.typography, language = NativeLanguage.current
      defer { host.typography = originalType; NativeLanguage.current = language }
      NativeLanguage.current = "en"
      host.typography.uiFontSize = 18
      let sample = EditorWelcome(host)
      sample.frame = NSRect(x: 0, y: 0, width: 560, height: 390)
      sample.layoutSubtreeIfNeeded()
      guard sample.document.frame.maxX < sample.folder.frame.minX, sample.document.frame.width < 260,
        !sample.document.hidesArtwork && !sample.folder.hidesArtwork else {
        throw BundleFailure("The narrowest two-column layout must retain both illustrations")
      }
      sample.setFrameSize(NSSize(width: 285, height: 390))
      sample.layoutSubtreeIfNeeded()
      guard !sample.heading.frame.intersects(sample.create.frame), sample.folder.frame.maxY <= sample.bounds.height,
        sample.document.frame.maxY < sample.folder.frame.minY,
        sample.folder.labelSize.width <= sample.folder.frame.width - (sample.folder.hidesArtwork ? 28 : 100) else {
        throw BundleFailure("Large English controls must fit in a compact workspace")
      }
    }
    host.toggleDetailPanel(.todo)
    host.setWorkspaceRoot(nil)
    window.setContentSize(NSSize(width: 1200, height: 800))
    host.open(store.url)
    guard host.formatTools?.isHidden == false, host.editorWelcome == nil, compact.superview == nil, !host.editorPage.isHidden, host.current != nil else {
      throw BundleFailure("Opening a document must remove the welcome page")
    }
    print("PASS native welcome: create, open, workspace state, narrow and wide layouts.")
    let session = host.current!
    let doc = session.document
    func check(_ condition: Bool, _ message: String) throws {
      if !condition { throw BundleFailure("Settings: " + message) }
    }
    func waitForSheet() { RunLoop.current.run(until: Date().addingTimeInterval(0.38)) }
    func openPanel() throws -> SettingsPanel {
      host.settingsButton?.performClick(nil)
      waitForSheet()
      guard let sheet = window.attachedSheet, let panel = sheet.windowController as? SettingsPanel else {
        throw BundleFailure("Settings: missing panel")
      }
      sheet.contentView?.layoutSubtreeIfNeeded()
      return panel
    }
    func descendants(_ parent: NSView) -> [NSView] {
      [parent] + parent.subviews.flatMap(descendants)
    }
    let panel = try openPanel()
    let content = panel.window!.contentView!
    let views = descendants(content)
    let tabs = views.compactMap { $0 as? SettingsCategoryButton }.sorted { $0.tag < $1.tag }
    try check(tabs.count == 6, "six tabs")
    func retentionPicker(_ panel: SettingsPanel) throws -> NSPopUpButton {
      guard let picker = descendants(panel.window!.contentView!).first(where: {
        $0.identifier?.rawValue == "retention"
      }) as? NSPopUpButton else { throw BundleFailure("Settings: missing retention picker") }
      return picker
    }
    try check(try retentionPicker(panel).selectedItem?.representedObject as? String == "0",
      "the initial retention control reflects that automatic deletion is disabled")
    guard let first = tabs.first, let second = tabs.dropFirst().first,
      let panelWindow = content.window, panelWindow.makeFirstResponder(first),
      let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: panelWindow.windowNumber, context: nil,
        characters: "\u{f701}", charactersIgnoringModifiers: "\u{f701}", isARepeat: false, keyCode: 125)
    else { throw BundleFailure("Settings: cannot focus category") }
    first.keyDown(with: down)
    try check(panelWindow.firstResponder === second && second.state == .on &&
      (second.accessibilityValue() as? NSNumber)?.intValue == 1,
      "Down selects and announces the next settings page")
    guard let sizeField = views.first(where: { $0.identifier?.rawValue == "editorSize-value" }) as? NSTextField,
      let sizeSlider = views.first(where: { $0.identifier?.rawValue == "editorSize" }) as? NSSlider else {
      throw BundleFailure("Settings: missing font size controls")
    }
    func enterSize(_ text: String) throws {
      guard panelWindow.makeFirstResponder(sizeField), let editor = sizeField.currentEditor() as? NSTextView else {
        throw BundleFailure("Settings: cannot edit a number")
      }
      editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    }
    try enterSize("21")
    first.performClick(nil)
    try check(sizeField.currentEditor() == nil && sizeSlider.integerValue == 21 && first.state == .on,
      "switching categories commits the number and releases the hidden field editor")
    second.performClick(nil)
    try enterSize("23")
    panel.reset()
    panelWindow.makeFirstResponder(first)
    try check(sizeField.currentEditor() == nil && sizeField.integerValue == 16 && sizeSlider.integerValue == 16,
      "pending input cannot overwrite restored defaults")
    func choose(_ key: String, _ value: String) throws {
      guard let field = views.first(where: { $0.identifier?.rawValue == key }) as? NSPopUpButton,
        let item = field.itemArray.first(where: { $0.representedObject as? String == value })
      else { throw BundleFailure("Settings: missing \(key) / \(value)") }
      field.select(item)
      field.sendAction(field.action, to: field.target)
    }
    func adjust(_ key: String, _ value: Double) throws {
      guard let slider = views.first(where: { $0.identifier?.rawValue == key }) as? NSSlider,
        slider.isEnabled else { throw BundleFailure("Settings: missing \(key)") }
      slider.doubleValue = value
      slider.sendAction(slider.action, to: slider.target)
    }
    for tab in tabs {
      tab.performClick(nil)
      content.layoutSubtreeIfNeeded()
      try check(tabs.filter { $0.state == .on }.count == 1 && tab.state == .on &&
        views.contains { $0.identifier?.rawValue == "settings-title" && ($0 as? NSTextField)?.stringValue == tab.title },
        "selected category and visible heading agree")
      try mediaScreenshot(content, path: "/private/tmp/kangaroo-native-settings-page-\(tab.tag).png")
      let grids = views.compactMap { $0 as? NSGridView }.filter { !$0.isHidden }
      if tab.tag == 0 { try mediaScreenshot(content, path: "/private/tmp/kangaroo-native-settings-zh.png") }
      try check(grids.count == 1 && grids[0].frame.width > 350 && grids[0].frame.minY >= -1, "layout of \(tab.title) \(grids.map { $0.frame })")
      if tab.tag == 1 {
        try mediaScreenshot(content, path: "/private/tmp/kangaroo-native-settings.png")
      }
    }
    tabs[0].performClick(nil)
    let beforePreview = NativeTheme.current.id
    guard let tint = views.first(where: { $0.identifier?.rawValue == "calendarTint" }) as? NSSlider,
      let preview = views.compactMap({ $0 as? SettingsThemePreview }).first else {
      throw BundleFailure("Settings: missing calendar tint")
    }
    try choose("theme", "light-garden")
    try check(tint.integerValue == 28, "stronger default event tint on light themes")
    guard let tintField = views.first(where: { $0.identifier?.rawValue == "calendarTint-value" }) as? NSTextField
    else { throw BundleFailure("Settings: missing calendar tint field") }
    tintField.integerValue = 120
    tintField.sendAction(tintField.action, to: tintField.target)
    try check(tint.integerValue == 100 && tintField.integerValue == 100, "calendar tint clamps typed values")
    try adjust("calendarTint", 55)
    try check(preview.calendarAppearance.light == 55 && host.calendarAppearance.light == 55 &&
      CalendarEventAppearance.load(defaults).light == 28, "preview does not persist changes")
    try mediaScreenshot(content, path: "/private/tmp/calendar-tint-settings.png")
    try choose("theme", "dark-pure-black")
    try check(tint.integerValue == 24, "dark theme default is independent")
    try adjust("calendarTint", 35)
    try choose("theme", "light-snow")
    try check(tint.integerValue == 55, "light themes share a pending tint")
    try choose("theme", "dark-pure-black")
    try check(views.compactMap { $0 as? SettingsThemePreview }.first?.palette.id == "dark-pure-black" &&
      NativeTheme.current.id == beforePreview, "preview only changes pending appearance")
    try choose("language", "en")
    try choose("uiFont", "ui-plex")
    try choose("editorFont", "editor-plex-mono")
    try adjust("editorSize", 19)
    try adjust("line", 1.57)
    try adjust("paragraph", 8)
    try choose("media", "center")
    try check(views.first { $0.identifier?.rawValue == "offset" }.map { ($0 as? NSSlider)?.isEnabled == false } == true,
      "center disables offset")
    try choose("media", "offset")
    try adjust("offset", 6.5)
    try adjust("left", 25)
    try adjust("right", 30)
    try adjust("tree", 7)
    try adjust("todo", 8)
    tabs[3].performClick(nil)
    try adjust("opacity", 37)
    try check(host.outline.settings.opacity == 37, "live outline")
    let toggle = views.compactMap { $0 as? NSButton }.first { $0.title == "显示番茄钟入口" }
    try check(toggle?.accessibilityLabel() == "显示番茄钟入口",
      "screen readers announce what the feature checkbox controls")
    toggle?.state = .off
    panel.save()
    waitForSheet()
    let saved = host.preferencesSnapshot()
    try check(saved.calendarAppearance == CalendarEventAppearance(light: 55, dark: 35) &&
      CalendarEventAppearance.load(defaults) == saved.calendarAppearance, "both calendar tints persist")
    try check(!saved.pomodoro && host.pomodoroPaneButton?.isHidden == true && saved.theme == "dark-pure-black"
      && saved.language == "en" && saved.outline.opacity == 37 && host.configuredTrashRetention == nil, "save, opt-in retention")
    try check(saved.typography == EditorTypography.load(defaults) && saved.typography.ui(12).fontName == "IBMPlexSans-Regular"
      && host.textViews.first?.baseFont.fontName == "IBMPlexMono-Regular" && host.textViews.first?.baseFont.pointSize == 19,
      "font registration and renderer \(saved.typography.ui(12).fontName) \(host.textViews.first?.baseFont.fontName ?? "-")")
    try check(abs(saved.typography.editorLineHeight - 1.55) < 0.001 && host.blocks.spacing == 8
      && host.tree.spacing == 7 && host.todoRows.spacing == 8 && saved.leftWidth == 25 && saved.rightWidth == 30
      && MediaPosition.load(defaults).leftOffset == 6.5, "spacing and widths")
    try check(session.document == doc && !session.dirty, "presentation must not edit content")
    let file = NSApp.mainMenu?.item(withTitle: "File")?.submenu
    try check(file?.items.contains { $0.action == #selector(showSettings) && $0.keyEquivalent == "," } == true
      && file?.items.contains { $0.action == #selector(importMarkdownFolder) && $0.keyEquivalentModifierMask == [.command,.option] } == true, "English menu and shortcuts")
    let again = try openPanel()
    try check(again.window?.title == "Settings", "localized panel")
    try mediaScreenshot(again.window!.contentView!, path: "/private/tmp/kangaroo-native-settings-en.png")
    again.reset()
    try check(host.calendarAppearance == CalendarEventAppearance(), "preview default calendar tints")
    again.cancel()
    waitForSheet()
    try check(host.calendarAppearance == saved.calendarAppearance && CalendarEventAppearance.load(defaults) == saved.calendarAppearance,
      "cancel restores calendar tints")
    try check(host.outline.settings.opacity == 37 && host.typography == saved.typography
      && host.configuredTrashRetention == nil, "cancel rolls back preview and reset")
    print("PASS native settings: six pages, language and shortcuts, fonts, spacing, widths, media offset, theme, outline preview, Pomodoro, persistence and cancellation.")

    let trash = TrashStore(root: root)
    try Data([17]).write(to: store.url.appendingPathComponent("attachments/retention.bin"))
    let item = try trash.trashAttachment("attachments/retention.bin", bundle: store)
    func ageItem(_ days: Int) throws {
      var metadata = item.metadata
      let date = Date(timeIntervalSinceNow: -Double(days) * 86400)
      metadata["deletedAt"] = .string(ISO8601DateFormatter().string(from: date))
      try metadata.encoded().write(to: URL(fileURLWithPath: item.metadataPath))
    }
    try ageItem(45)
    host.showTrash()
    guard let bin = host.trashPanel else { throw BundleFailure("Settings: missing trash window") }
    defer { bin.close() }
    func chooseRetention(_ days: Int, in panel: SettingsPanel) throws {
      let picker = try retentionPicker(panel)
      guard let choice = picker.itemArray.first(where: { $0.representedObject as? String == String(days) })
      else { throw BundleFailure("Settings: missing retention choice") }
      picker.select(choice)
      picker.sendAction(picker.action, to: picker.target)
    }
    let enable = try openPanel()
    try chooseRetention(90, in: enable)
    var warnings: [String] = []
    enable.retentionConfirmation = { warnings.append($0); return false }
    enable.save()
    try check(warnings.last?.contains("90 days") == true && window.attachedSheet === enable.window &&
      host.configuredTrashRetention == nil, "cancel keeps the settings sheet open without activating cleanup")
    try check(try retentionPicker(enable).selectedItem?.representedObject as? String == "0",
      "cancel restores the effective policy without discarding the sheet")
    try chooseRetention(90, in: enable)
    enable.retentionConfirmation = { _ in true }
    enable.save()
    waitForSheet()
    try check(host.configuredTrashRetention == 90 && bin.configuredRetention == 90 && bin.items.count == 1,
      "the open bin adopts a confirmed retention policy")
    let shorten = try openPanel()
    try chooseRetention(30, in: shorten)
    shorten.retentionConfirmation = { warnings.append($0); return false }
    shorten.save()
    try check(try trash.items().count == 1 && warnings.last?.contains("30 days") == true &&
      host.configuredTrashRetention == 90, "declining a shorter period keeps recoverable items")
    shorten.reset()
    shorten.save()
    waitForSheet()
    try ageItem(120)
    bin.reload()
    try check(warnings.count == 2 && host.configuredTrashRetention == 0 &&
      bin.retentionPicker.selectedTag() == 0 && bin.items.count == 1,
      "reset disables expiration even in a previously open recycle bin")
    print("PASS native settings: cleanup opt-in, cancellation, reset and live Recycle Bin policy.")
  }
}
