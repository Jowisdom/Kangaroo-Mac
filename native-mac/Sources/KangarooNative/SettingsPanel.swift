import AppKit
import KangarooCore

final class SettingsPanel: NSWindowController {
  private weak var app: NativeApp?
  private let original: AppPreferences
  private let pages = NSView()
  private let pageTitle = NSTextField(labelWithString: "")
  private let preview = SettingsThemePreview()
  private let hint = NSTextField(wrappingLabelWithString: "")
  private let section = NSTextField(labelWithString: "")
  private var tabs: [NSButton] = []
  private var grids: [NSGridView] = []
  private var popups: [String: NSPopUpButton] = [:]
  private var numbers: [String: NSSlider] = [:]
  private var fields: [String: NSTextField] = [:]
  private let feature = NSButton(checkboxWithTitle: "", target: nil, action: nil)
  var retentionConfirmation: ((String) -> Bool)?
  private var selectedPage = 0
  private var localize: (String) -> String { NativeLanguage.text }

  init(_ app: NativeApp) {
    self.app = app
    original = app.preferencesSnapshot()
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 748, height: 398),
      styleMask: [.titled], backing: .buffered, defer: false)
    super.init(window: panel)
    panel.title = localize("设置")
    let content = panel.contentView!
    panel.backgroundColor = NativeTheme.color("editor-bg-start")
    let navigation = NSStackView()
    let rail = NSView()
    rail.wantsLayer = true
    rail.layer?.backgroundColor = NativeTheme.color("sidebar-bg-start").cgColor
    let footer = NSBox()
    footer.boxType = .separator
    pageTitle.font = .systemFont(ofSize: 18, weight: .semibold)
    pageTitle.textColor = NativeTheme.color("text")
    pageTitle.identifier = .init("settings-title")
    hint.font = .systemFont(ofSize: 13)
    hint.textColor = NativeTheme.color("text-soft")
    hint.preferredMaxLayoutWidth = 462
    section.font = .systemFont(ofSize: 12, weight: .semibold)
    section.textColor = NativeTheme.color("text-soft")
    navigation.orientation = .vertical
    navigation.spacing = 3
    let divider = NSBox()
    divider.boxType = .separator
    let actions = NSStackView()
    let reset = NSButton(title: localize("恢复默认"), target: self, action: #selector(reset))
    let cancel = NSButton(title: localize("取消"), target: self, action: #selector(cancel))
    let save = NSButton(title: localize("保存设置"), target: self, action: #selector(save))
    cancel.keyEquivalent = "\u{1b}"
    save.keyEquivalent = "\r"
    for button in [reset, NSView(), cancel, save] { actions.addArrangedSubview(button) }
    for view in [rail, navigation, divider, pages, actions, pageTitle, preview, hint, section, footer] {
      view.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(view)
    }
    NSLayoutConstraint.activate([
      rail.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      rail.topAnchor.constraint(equalTo: content.topAnchor),
      rail.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
      rail.bottomAnchor.constraint(equalTo: footer.topAnchor),
      footer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      footer.heightAnchor.constraint(equalToConstant: 1),
      footer.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -14),
      pageTitle.leadingAnchor.constraint(equalTo: pages.leadingAnchor),
      pageTitle.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
      hint.leadingAnchor.constraint(equalTo: pages.leadingAnchor),
      hint.trailingAnchor.constraint(equalTo: pages.trailingAnchor),
      hint.topAnchor.constraint(equalTo: pages.topAnchor, constant: 58),
      preview.leadingAnchor.constraint(equalTo: pages.leadingAnchor),
      preview.trailingAnchor.constraint(equalTo: pages.trailingAnchor),
      preview.bottomAnchor.constraint(equalTo: pages.bottomAnchor, constant: -16),
      preview.heightAnchor.constraint(equalToConstant: 80),
      navigation.widthAnchor.constraint(equalToConstant: 196),
      navigation.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
      navigation.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
      divider.topAnchor.constraint(equalTo: content.topAnchor),
      divider.bottomAnchor.constraint(equalTo: footer.topAnchor),
      divider.leadingAnchor.constraint(equalTo: navigation.trailingAnchor, constant: 14),
      divider.widthAnchor.constraint(equalToConstant: 1),
      pages.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 20),
      pages.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
      pages.topAnchor.constraint(equalTo: pageTitle.bottomAnchor, constant: 12),
      pages.bottomAnchor.constraint(equalTo: divider.bottomAnchor),
      actions.leadingAnchor.constraint(equalTo: navigation.leadingAnchor),
      actions.trailingAnchor.constraint(equalTo: pages.trailingAnchor),
      actions.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
    ])
    for (index, entry) in [("外观与语言","paintpalette"), ("编辑器","textformat"), ("侧边栏","sidebar.left"),
      ("大纲","list.bullet.indent"), ("功能","switch.2"), ("回收站","trash")].enumerated() {
      let title = localize(entry.0)
      let button = SettingsCategoryButton(title: title, target: self, action: #selector(selectTab(_:)))
      button.image = NSImage(systemSymbolName: entry.1, accessibilityDescription: nil)
      button.imagePosition = .imageLeading
      button.alignment = .left
      button.isBordered = false
      button.setAccessibilityLabel(title)
      button.setButtonType(.pushOnPushOff)
      button.tag = index
      button.widthAnchor.constraint(equalToConstant: 196).isActive = true
      button.heightAnchor.constraint(equalToConstant: 36).isActive = true
      tabs.append(button)
      navigation.addArrangedSubview(button)
      let grid = NSGridView()
      grid.rowSpacing = index == 1 ? 9 : 15
      grid.columnSpacing = 12
      grid.yPlacement = .center
      grid.translatesAutoresizingMaskIntoConstraints = false
      pages.addSubview(grid)
      NSLayoutConstraint.activate([grid.topAnchor.constraint(equalTo: pages.topAnchor, constant: 6),
        grid.leadingAnchor.constraint(equalTo: pages.leadingAnchor), grid.trailingAnchor.constraint(equalTo: pages.trailingAnchor)])
      grids.append(grid)
    }
    popup(0, "theme", "主题", ThemePalette.all.map { ($0.id, localize($0.name)) })
    popup(0, "language", "语言", [("zh", "中文"), ("en", "English")])
    let fonts = NSFontManager.shared.availableFontFamilies.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
      .map { ($0, $0) }
    popup(0, "uiFont", "界面字体", [("ui-system", localize("系统 · 平台字体")), ("ui-plex", "IBM Plex Sans")] + fonts)
    slider(0, "uiSize", "界面字号", 12, 18)
    let range = CalendarEventAppearance.range
    slider(0, "calendarTint", "日历事项底色浓度 (%)", range.lowerBound, range.upperBound)
    let tintHint = localize("数值越大，事项底色越浓。浅色主题和深色主题分别保存。")
    numbers["calendarTint"]?.toolTip = tintHint
    fields["calendarTint"]?.toolTip = tintHint
    popup(1, "editorFont", "编辑字体", [("editor-system", localize("系统 · 平台等宽")), ("editor-plex-mono", "IBM Plex Mono")] + fonts)
    slider(1, "editorSize", "编辑字号", 12, 24)
    slider(1, "line", "编辑区行间距", 1, 2, step: 0.05)
    slider(1, "paragraph", "编辑区段间距", 0, 20)
    slider(1, "editorWidth", "编辑区内容宽度 (%)", 50, 100)
    popup(1, "media", "图片 / 附件 / PDF 默认位置", zip(MediaPosition.choices,
      ["左对齐","居中","右对齐","左侧距离"].map(localize)).map { ($0, $1) })
    slider(1, "offset", "左侧距离（ch）", 0, 40, step: 0.5)
    slider(2, "left", "左侧边栏默认宽度 (%)", 10, 60, step: 0.5)
    slider(2, "right", "右侧边栏默认宽度 (%)", 10, 50, step: 0.5)
    slider(2, "tree", "目录树条目间距", 0, 12)
    slider(2, "todo", "待办条目间距", 0, 12)
    slider(3, "opacity", "展开面板背景不透明度", 0, 100)
    slider(3, "height", "大纲显示高度", 25, 100, step: 5)
    slider(3, "length", "大纲线条长度", 50, 200, step: 10)
    feature.title = localize("显示番茄钟入口")
    row(4, "番茄钟", feature)
    feature.setAccessibilityLabel(feature.title)
    popup(5, "retention", "自动清理时间", TrashStore.retentionChoices.map {
      (String($0), $0 == 0 ? localize("永不自动清理") : NativeLanguage.current == "en" ? "After \($0) days" : "\($0) 天后")
    })
    for grid in grids {
      grid.column(at: 0).width = 193
      grid.column(at: 0).xPlacement = .leading
      grid.column(at: 1).xPlacement = .fill
    }
    let mediaRow = grids[1].row(at: 5)
    mediaRow.topPadding = 30
    section.stringValue = localize("媒体卡片")
    section.leadingAnchor.constraint(equalTo: pages.leadingAnchor).isActive = true
    section.bottomAnchor.constraint(equalTo: popups["media"]!.topAnchor, constant: -7).isActive = true
    preview.setAccessibilityElement(true)
    preview.setAccessibilityRole(.image)
    panel.initialFirstResponder = tabs[0]
    load(original)
    selectTab(tabs[0])
  }
  required init?(coder: NSCoder) { fatalError() }

  private func row(_ page: Int, _ key: String, _ control: NSView) {
    let label = NSTextField(wrappingLabelWithString: localize(key))
    label.font = .systemFont(ofSize: 13)
    label.textColor = NativeTheme.color("text")
    label.preferredMaxLayoutWidth = 191
    control.setAccessibilityLabel(label.stringValue)
    grids[page].addRow(with: [label, control])
  }

  private func popup(_ page: Int, _ key: String, _ label: String, _ items: [(String, String)]) {
    let popup = NSPopUpButton()
    popup.identifier = .init(key)
    popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for (value, title) in items {
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      item.representedObject = value
      popup.menu?.addItem(item)
    }
    popup.target = self
    popup.action = #selector(changed(_:))
    popups[key] = popup
    row(page, label, popup)
  }

  private func slider(_ page: Int, _ key: String, _ label: String, _ min: Double, _ max: Double, step: Double = 1) {
    let slider = NSSlider(value: min, minValue: min, maxValue: max, target: self, action: #selector(changed(_:)))
    slider.isContinuous = true
    slider.identifier = .init(key)
    slider.setAccessibilityLabel(localize(label))
    slider.tag = Int((step * 100).rounded())
    let field = NSTextField()
    field.identifier = .init(key + "-value")
    field.setAccessibilityLabel(localize(label))
    field.alignment = .right
    field.widthAnchor.constraint(equalToConstant: 54).isActive = true
    field.target = self
    field.action = #selector(changed(_:))
    (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
    let format = NumberFormatter()
    format.numberStyle = .decimal
    format.maximumFractionDigits = 2
    format.usesGroupingSeparator = false
    field.formatter = format
    fields[key] = field
    numbers[key] = slider
    row(page, label, NSStackView(views: [slider, field]))
  }

  @objc private func selectTab(_ sender: NSButton) {
    // AppKit need not move focus when a borderless category button is clicked.
    // Finish the active number before hiding the page that owns its editor.
    if let window, fields.values.contains(where: { $0.currentEditor() != nil }),
      !window.makeFirstResponder(sender) {
      sender.state = selectedPage == sender.tag ? .on : .off
      return
    }
    selectedPage = sender.tag
    pageTitle.stringValue = sender.title
    section.isHidden = selectedPage != 1
    preview.isHidden = selectedPage != 0
    hint.isHidden = selectedPage < 4
    if selectedPage == 4 { hint.stringValue = localize("控制右侧栏的番茄钟入口，已有的专注记录会保留。") }
    if selectedPage == 5 { updateRetentionHint() }
    for (i, tab) in tabs.enumerated() {
      tab.state = i == selectedPage ? .on : .off
      tab.setAccessibilityValue(i == selectedPage ? 1 : 0)
      tab.needsDisplay = true
      grids[i].isHidden = i != selectedPage
    }
    window?.recalculateKeyViewLoop()
  }

  private func updateRetentionHint() {
    let english = NativeLanguage.current == "en"
    if choice("retention") == "0" {
      hint.stringValue = english ? "Items stay in the Recycle Bin until you restore or delete them."
        : "回收站中的项目会一直保留，直到你手动恢复或永久删除。"
    } else {
      hint.stringValue = english ? "Applies to all workspaces. Saving can immediately and permanently delete items past this limit. Items without a valid deletion date are kept."
        : "此设置适用于所有工作空间。保存后，已到期的项目可能会立即被永久删除。删除时间不明的项目会保留。"
    }
  }

  private func load(_ values: AppPreferences) {
    let type = values.typography
    for (key, value) in ["theme":values.theme, "language":values.language, "media":values.media.position,
      "retention":String(values.retention), "uiFont":type.uiFont == "custom" ? type.uiFontCustom : type.uiFont,
      "editorFont":type.editorFont == "custom" ? type.editorFontCustom : type.editorFont] {
      let popup = popups[key]!
      popup.selectItem(at: popup.itemArray.firstIndex { $0.representedObject as? String == value } ?? 0)
    }
    for (key, value) in ["uiSize":Double(type.uiFontSize), "editorSize":Double(type.editorFontSize),
      "line":type.editorLineHeight, "paragraph":type.editorParagraphSpacing, "editorWidth":values.editorWidth,
      "offset":values.media.leftOffset, "left":values.leftWidth, "right":values.rightWidth, "tree":values.treeSpacing,
      "todo":values.todoSpacing, "opacity":Double(values.outline.opacity), "height":Double(values.outline.height),
      "length":Double(values.outline.lineLength)] {
      numbers[key]?.doubleValue = value
      fields[key]?.doubleValue = value
    }
    preview.calendarAppearance = values.calendarAppearance
    feature.state = values.pomodoro ? .on : .off
    updateOffset()
    updatePreview()
    if selectedPage == 5 { updateRetentionHint() }
  }

  private func updatePreview() {
    let palette = ThemePalette.named(choice("theme"))
    preview.palette = palette
    let strength = preview.calendarAppearance[palette]
    numbers["calendarTint"]?.integerValue = strength
    fields["calendarTint"]?.integerValue = strength
    preview.title = localize(palette.name)
    preview.setAccessibilityLabel(localize("预览") + " · " + preview.title)
    var type = EditorTypography()
    type.uiFont = choice("uiFont")
    if !["ui-system", "ui-plex"].contains(type.uiFont) {
      type.uiFontCustom = type.uiFont
      type.uiFont = "custom"
    }
    type.uiFontSize = numbers["uiSize"]?.integerValue ?? 14
    preview.font = type.ui(14)
  }

  private func choice(_ key: String) -> String { popups[key]?.selectedItem?.representedObject as? String ?? "" }
  private func updateOffset() {
    let enabled = choice("media") == "offset"
    numbers["offset"]?.isEnabled = enabled
    fields["offset"]?.isEnabled = enabled
  }
  private var outline: OutlineAppearance {
    .init(opacity: numbers["opacity"]!.integerValue, height: numbers["height"]!.integerValue,
      lineLength: numbers["length"]!.integerValue)
  }
  @objc private func changed(_ sender: NSControl) {
    // The tint control updates its own preview while dragging. Avoid reloading fonts on every step.
    defer {
      if selectedPage == 0, sender !== numbers["calendarTint"], sender !== fields["calendarTint"] { updatePreview() }
    }
    if sender === popups["media"] { updateOffset(); return }
    if sender === popups["retention"] { if selectedPage == 5 { updateRetentionHint() }; return }
    guard let key = sender.identifier?.rawValue.replacingOccurrences(of: "-value", with: ""),
      let slider = numbers[key], let field = fields[key] else { return }
    let step = Double(slider.tag) / 100
    slider.doubleValue = (sender.doubleValue / step).rounded() * step
    field.doubleValue = slider.doubleValue
    if key == "calendarTint" {
      preview.calendarAppearance[preview.palette] = slider.integerValue
      app?.calendarAppearance = preview.calendarAppearance
    }
    if selectedPage == 3 { app?.outline.settings = outline }
  }

  private func discardNumberEntry() {
    for field in fields.values where field.currentEditor() != nil { _ = field.abortEditing() }
  }

  @objc func reset() {
    discardNumberEntry()
    var values = AppPreferences()
    values.language = original.language
    load(values)
    app?.outline.settings = values.outline
    app?.calendarAppearance = values.calendarAppearance
  }
  @objc func cancel() {
    discardNumberEntry()
    app?.outline.settings = original.outline
    app?.calendarAppearance = original.calendarAppearance
    if let window { window.sheetParent?.endSheet(window, returnCode: .cancel) }
  }
  @objc func save() {
    guard let window, window.makeFirstResponder(nil) else { return }
    var values = original
    values.theme = choice("theme")
    values.calendarAppearance = preview.calendarAppearance
    values.language = choice("language")
    values.pomodoro = feature.state == .on
    values.outline = outline
    values.retention = Int(choice("retention")) ?? original.retention
    let changeRetention = values.retention != original.retention
    if changeRetention, !TrashRetention.confirm(values.retention, replacing: app?.configuredTrashRetention,
      using: retentionConfirmation) {
      // Discard only the declined policy. All other edits remain available to save.
      let previous = String(app?.configuredTrashRetention ?? 0)
      if let picker = popups["retention"],
        let item = picker.itemArray.first(where: { $0.representedObject as? String == previous }) {
        picker.select(item)
        selectTab(tabs[5])
        hint.stringValue = NativeLanguage.current == "en" ? "Cleanup cancelled. The previous retention setting is unchanged. Your other changes are still pending."
          : "已取消清理，保留期限未更改。其他设置仍可继续编辑或保存。"
        window.makeFirstResponder(picker)
      }
      return
    }
    let ui = choice("uiFont"), editor = choice("editorFont")
    let customUI = !["ui-system", "ui-plex"].contains(ui)
    let customEditor = !["editor-system", "editor-plex-mono"].contains(editor)
    values.typography = EditorTypography(uiFont: customUI ? "custom" : ui, uiFontCustom: customUI ? ui : "",
      editorFont: customEditor ? "custom" : editor, editorFontCustom: customEditor ? editor : "",
      uiFontSize: numbers["uiSize"]!.integerValue, editorFontSize: numbers["editorSize"]!.integerValue,
      editorLineHeight: numbers["line"]!.doubleValue, editorParagraphSpacing: numbers["paragraph"]!.doubleValue)
    values.media = MediaPosition(position: choice("media"), leftOffset: numbers["offset"]!.doubleValue)
    values.editorWidth = numbers["editorWidth"]!.doubleValue
    values.leftWidth = numbers["left"]!.doubleValue
    values.rightWidth = numbers["right"]!.doubleValue
    values.treeSpacing = numbers["tree"]!.doubleValue
    values.todoSpacing = numbers["todo"]!.doubleValue
    // Applying the theme dismisses overlays. Finish before AppKit resumes the draft.
    app?.savePreferences(values, changeRetention: changeRetention)
    window.sheetParent?.endSheet(window, returnCode: .OK)
  }
}

extension NativeApp {
  @objc func showSettings() {
    if rendererClosed { revealAppWindow().showSettings(); return }
    guard window.attachedSheet == nil else { return }
    let draft = (formatPopover as? TodoScheduleDialog).flatMap { $0.isShown ? $0 : nil }
    guard draft?.canSuspend != false else { return }
    focused?.unmarkText()
    if draft != nil { window.makeFirstResponder(nil) }
    formatPopover?.close()
    let panel = SettingsPanel(self)
    window.beginSheet(panel.window!) { [panel, draft] _ in
      panel.window?.orderOut(nil)
      draft?.resumeAfterSettings()
    }
  }
}
