import AppKit
import KangarooCore

extension NativeApp {
  func themeChecks() throws {
    let previous = sessions
    let previousIndex = activeIndex
    let previousTheme = NativeTheme.current.id
    let saved = themeDefaults, suite = UUID().uuidString
    themeDefaults = UserDefaults(suiteName: suite)!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "native-theme-" + UUID().uuidString)
    let store = try BundleStore.create(at: root.appendingPathComponent("主题检查.kangaroo"))
    let session = Session(store)
    try Data([0, 1, 2]).write(to: store.url.appendingPathComponent("attachments/theme.bin"))
    sessions = [session]
    activeIndex = 0
    defer {
      sessions = previous
      activeIndex = previousIndex
      themeDefaults.removePersistentDomain(forName: suite)
      themeDefaults = saved
      applyTheme(previousTheme, persist: false)
      try? FileManager.default.removeItem(at: root)
    }
    let input = try JSONDecoder().decode(
      JSONValue.self,
      from: Data(
        #"""
        {"type":"doc","future":{"keep":true},"content":[
          {"type":"heading","attrs":{"level":1},"content":[{"type":"text","text":"原生主题与编辑器"}]},
          {"type":"paragraph","content":[{"type":"text","text":"中文 😀 保留光标与格式。"},{"type":"text","text":"独立文字颜色","marks":[{"type":"textColor","attrs":{"color":"#32865b","future":7}}]},{"type":"kangarooInlineMath","attrs":{"latex":"x^2","delimiter":"dollar"}}]},
          {"type":"blockquote","content":[{"type":"paragraph","content":[{"type":"text","text":"主题切换不修改文件内容。"}]}]},
          {"type":"codeBlock","attrs":{"language":"swift"},"content":[{"type":"text","text":"let message = \"你好，Kangaroo\"\nprint(message)"}]},
          {"type":"table","content":[{"type":"tableRow","content":[{"type":"tableHeader","content":[{"type":"paragraph","content":[{"type":"text","text":"原生表头"}]}]},{"type":"tableCell","attrs":{"backgroundColor":"#123456"},"content":[{"type":"paragraph","content":[{"type":"text","text":"自定义背景"},{"type":"text","text":"保留颜色","marks":[{"type":"textColor","attrs":{"color":"#ffce87"}}]}]}]},{"type":"tableCell","attrs":{"backgroundColor":"#ffffff"},"content":[{"type":"paragraph","content":[{"type":"text","text":"白色背景"}]}]}]}]},
          {"type":"kangarooAttachment","attrs":{"href":"attachments/theme.bin","label":"主题附件"}}
        ]}
        """#.utf8))
    render()
    change(input, session: session, rerender: true)
    var doc = input
    doc["content"] = .array(input.children + [.paragraph()])
    restoreSelection(EditorSelection(path: [1], range: NSRange(location: 3, length: 2)))
    func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try value() else { throw BundleFailure("Theme: " + message) }
    }
    for palette in ThemePalette.all {
      applyTheme(palette.id, persist: false)
      for percent in [5, 28, 55, 100] {
        let appearance = CalendarEventAppearance(light: percent, dark: percent)
        for tint in WorkspaceTodo.calendarColors.compactMap({ RichText.color($0) }) + [.white, .black] {
          for checked in [true, false] {
            let colors = appearance.colors(for: tint, checked: checked, palette: palette)
            try check(NativeTheme.contrast(colors.ink, on: colors.surface) >= 4.5 &&
              NativeTheme.contrast(colors.time, on: colors.surface) >= 4.5, palette.id + " calendar event contrast")
          }
        }
      }
      let mode = PomodoroPane.selectedModeColors()
      try check(mode.background.alphaComponent == 1 && NativeTheme.contrast(mode.ink, on: mode.background) >= 5.5,
        palette.id + " Pomodoro selection contrast")
      let badge = NativeTheme.color("accent-strong")
      let sidebar = NativeTheme.color("right-sidebar-bg-start")
      let hover = NativeTheme.composite(DocumentTodoRow.hoverColor, over: sidebar)
      try check(DocumentTodoRow.hoverColor == palette.color("accent").withAlphaComponent(0.10)
        && NativeTheme.contrast(DocumentTodoRow.completedInk, on: hover) >= 4.5
        && NativeTheme.contrast(palette.color("right-text"), on: hover) >= 4.5,
        palette.id + " themed todo hover and title contrast")
      try check(NativeTheme.contrast(NativeTheme.contrastingInk(for: badge), on: badge) >= 4.5,
        palette.id + " selected todo count contrast")
      try check(NativeTheme.contrast(TodoModeButton.labelInk(selected: false), on: sidebar) >= 4.5,
        palette.id + " unselected todo label contrast")
      for stop in ["sidebar-tab-active-start", "sidebar-tab-active-end"] {
        let surface = NativeTheme.composite(NativeTheme.color(stop), over: sidebar)
        let calendar = NativeTheme.composite(NativeTheme.color(stop), over: NativeTheme.color("editor-bg-start"))
        try check(NativeTheme.contrast(NativeTheme.calendarSelectionInk, on: calendar) >= 4.5,
          palette.id + " calendar selection contrast " + stop)
        try check(NativeTheme.contrast(TodoModeButton.labelInk(selected: true), on: surface) >= 4.5,
          palette.id + " selected todo label contrast " + stop)
      }
      try check(
        session.document == doc && session.dirty && session.undo.canUndo,
        "theme is presentation only")
      try check(
        focused?.nodePath == [1] && focused?.selectedRange() == NSRange(location: 3, length: 2),
        "selection preserved")
      try check(
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
          == (palette.isDark ? .darkAqua : .aqua), "native control appearance")
      try check(focused?.selectedTextAttributes[.backgroundColor] as? NSColor == Self.editorSelectionColor
        && focused?.selectedTextAttributes[.foregroundColor] == nil, "system highlight preserves run colors")
      let attributed = focused!.attributedString()
      try check(
        attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
          == palette.color("editor-text"), "body color")
      let offset = (focused!.string as NSString).range(of: "独立文字颜色").location
      try check(
        attributed.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor
          == RichText.color("#32865b"), "explicit author color retained")
      try check(
        RichText.encode(attributed) == doc.children[1].children, "rich JSON survives recoloring")
      try check(
        themedSurfaces.allSatisfy {
          $0.0.layer?.sublayers?.contains(where: { $0.name == "KangarooTheme" }) == true
        }, "all surfaces painted")
      let cells = tableViews[[4]]!.regions
      try check(
        cells[0].view.layer?.backgroundColor == palette.color("native-table-header-bg").cgColor,
        "table header uses resolved theme color")
      try check(
        cells[1].view.layer?.backgroundColor == RichText.color("#123456")?.cgColor,
        "explicit cell background retained")
      for (column, hex) in [(1, "#123456"), (2, "#ffffff")] {
        let path = [4, 0, column, 0]
        guard let view = textViews.first(where: { $0.nodePath == path }),
          let ink = view.attributedString().attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
          let background = RichText.color(hex) else { throw BundleFailure("Missing table text") }
        try check(NativeTheme.contrast(ink, on: background) >= 4.5 &&
          NativeTheme.contrast(view.insertionPointColor, on: background) >= 3,
          "visible cell text and caret in " + palette.id)
        try check(view.attributes(for: .text("A"))[.foregroundColor] as? NSColor == ink,
          "new text follows cell background")
        try check(RichText.encode(view.attributedString()) == doc.node(at: path).children,
          "presentation contrast must not change table JSON")
        if column == 1 {
          try check(view.attributedString().attribute(.foregroundColor, at: 5, effectiveRange: nil) as? NSColor
            == RichText.color("#ffce87"), "preserve explicit table text color")
        }
      }
      try check(
        mediaViews.first?.layer?.backgroundColor == palette.color("native-media-bg").cgColor,
        "media background follows theme without system appearance leakage")
      window.contentView?.layoutSubtreeIfNeeded()
      try check(themeArtwork.count == (palette.id == "light-luoxiaohei" ? 3 : 0)
        && themeArtwork.allSatisfy { $0.image != nil && $0.bounds.width > 0 && $0.bounds.height > 0 && $0.hitTest(.zero) == nil },
        "v3 artwork enabled only on the corresponding theme")
      if ["dark-ocean", "dark-pure-black", "light-garden", "light-snow", "light-luoxiaohei"].contains(palette.id) {
        try mediaScreenshot(
          window.contentView!, path: "/private/tmp/kangaroo-native-theme-" + palette.id + ".png")
      }
    }
    let menu = NSApp.mainMenu!.items.first { $0.title == "主题" }!.submenu!
    try check(menu.items.compactMap { $0.representedObject as? String } == ThemePalette.all.map(\.id),
      "menu matches the complete ordered v3 theme list")
    let garden = menu.items.first { $0.representedObject as? String == "light-garden" }!
    selectTheme(garden)
    try check(
      themeDefaults.string(forKey: NativeTheme.preference) == "light-garden",
      "menu persists theme")
    _ = validateMenuItem(garden)
    try check(garden.state == .on, "menu selection")
    session.undo.undo()
    try check(session.document == store.originalDocument, "theme did not add an undo step")
    session.undo.redo()
    try check(session.document == doc, "redo survives theme switch")
    try session.store.save(session.document)
    try check(
      try BundleStore(url: store.url).originalDocument == doc, "theme does not enter saved JSON")
    print(
      "PASS native themes: 11 palettes, menu/persistence, light/dark controls, explicit colors, formulas, selection, undo/redo and saved data isolation."
    )
  }
}
