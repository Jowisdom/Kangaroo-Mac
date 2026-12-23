import AppKit

/// The macOS navigation rail remains available when the workspace column is closed.
final class NavigationRailView: NSView {
  override var isFlipped: Bool { true }
  let primary = SidebarRail()
  private let format: FormatToolButton, settings: FormatToolButton, collapse: FormatToolButton
  private var borderInset: CGFloat = 0
  private var leadingInset: NSLayoutConstraint!

  init(_ app: NativeApp) {
    primary.app = app
    primary.isNavigationRail = true
    primary.orientation = .vertical
    primary.alignment = .centerX
    primary.spacing = 2
    let workspace = app.chromeButton("显示目录", symbol: "folder", action: #selector(NativeApp.selectNavigationDirectory),
      side: 28, rail: (.workspace, primary))
    let search = app.chromeButton("显示搜索", symbol: "magnifyingglass", action: #selector(NativeApp.selectNavigationSearch),
      side: 28, rail: (.search, primary))
    let calendar = app.chromeButton("打开日历", symbol: "calendar", action: #selector(NativeApp.selectNavigationCalendar), side: 28)
    format = app.chromeButton("切换工具栏", symbol: "wrench.and.screwdriver.fill", action: #selector(NativeApp.toggleNavigationFormat), side: 28)
    settings = app.chromeButton("打开设置", symbol: "gearshape.fill", action: #selector(NativeApp.showSettings), side: 28)
    collapse = app.chromeButton("切换侧边栏", symbol: "chevron.left.2", action: #selector(NativeApp.toggleWorkspacePane), side: 28)
    for button in [calendar, format, settings, collapse] { button.isSidebarRailControl = true }
    for (button, key) in [(workspace, "directory"), (search, "search"), (calendar, "calendar"), (format, "format")] {
      button.image = NavigationArtwork.images[key]
    }
    super.init(frame: .zero)
    app.navigationRail = primary
    app.workspacePaneButton = workspace; app.workspaceSearchButton = search
    app.calendarButton = calendar; app.formatPaneButton = format; app.navigationCollapseButton = collapse; app.settingsButton = settings
    for view in [workspace, search, calendar] { primary.addArrangedSubview(view) }
    primary.restoreOrder()
    for view in [primary, format, settings, collapse] as [NSView] {
      addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false
    }
    leadingInset = primary.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
    NSLayoutConstraint.activate([
      leadingInset, primary.topAnchor.constraint(equalTo: topAnchor, constant: 4),
      format.centerXAnchor.constraint(equalTo: primary.centerXAnchor),
      settings.centerXAnchor.constraint(equalTo: primary.centerXAnchor),
      settings.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -39),
      collapse.centerXAnchor.constraint(equalTo: primary.centerXAnchor),
      format.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -69),
      collapse.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9)
    ])
    setAccessibilityRole(.group); setAccessibilityLabel(NativeLanguage.text("左侧导航"))
    identifier = .init("theme-left")
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func update(expanded: Bool) {
    borderInset = expanded ? 1 : 0
    leadingInset.constant = borderInset == 0 ? 4 : 4.5
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    let rect = bounds
    NativeTheme.color("left-sidebar-bg-start").setFill()
    rect.fill()
    let border = NativeTheme.color("button-border")
    border.setFill()
    NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    if borderInset > 0 {
      NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
      NSRect(x: 1, y: bounds.maxY - 1, width: bounds.width - 1, height: 1).fill()
    }
    border.withAlphaComponent(border.alphaComponent * 0.82).setFill()
    NSRect(x: borderInset == 0 ? 9 : 9.5, y: bounds.maxY - 100, width: 18, height: 1).fill()
  }
}

extension NativeApp {
  var navigationExpanded: Bool {
    calendarWorkspace != nil ? calendarNavigationExpanded : workspacePane.superview != nil
  }
  func buildNavigationRail(in root: NSView) -> NavigationRailView {
    let view = NavigationRailView(self)
    navigationChrome = view
    view.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(view)
    navigationWidth = view.widthAnchor.constraint(equalToConstant: 37)
    NSLayoutConstraint.activate([
      navigationWidth, view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      view.topAnchor.constraint(equalTo: root.topAnchor, constant: 40),
      view.bottomAnchor.constraint(equalTo: root.bottomAnchor)
    ])
    documentSplit.workspacePercent = navigationLayoutPreferences().sidebar
    documentSplit.onWorkspaceResize = { [weak self] in
      guard let self, let defaults = self.sidebarLayoutDefaults else { return }
      let previous = self.navigationLayoutPreferences()
      var values = ["sidebarWidth": self.documentSplit.workspacePercent,
        "editorWidth": previous.editor, "previewWidth": previous.preview]
      let stored = settingsObject(defaults, AppPreferences.layoutKey)
      for key in ["workspaceTreeItemSpacing", "todoItemSpacing"] where stored[key] != nil {
        values[key] = number(stored[key], key == "todoItemSpacing" ? 3 : 4, 0...12)
      }
      if let data = try? JSONSerialization.data(withJSONObject: values) {
        defaults.set(String(decoding: data, as: UTF8.self), forKey: "codex.layout.settings.v1")
      }
    }
    return view
  }

  func navigationLayoutPreferences() -> (sidebar: CGFloat, editor: CGFloat, preview: CGFloat) {
    let key = "codex.layout.settings.v1"
    let raw = sidebarLayoutDefaults?.string(forKey: key) ?? ""
    let values = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
      ?? sidebarLayoutDefaults?.dictionary(forKey: key) ?? [:]
    func normalize(_ key: String, _ fallback: Double, _ limits: ClosedRange<Double>) -> CGFloat {
      let number: Double?
      switch values[key] {
      case let value as NSNumber: number = value.doubleValue
      case let value as String:
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        number = trimmed.isEmpty ? 0 : Double(trimmed)
      case is NSNull: number = 0
      default: number = nil
      }
      let finite = number.flatMap { $0.isFinite ? $0 : nil } ?? fallback
      return (min(limits.upperBound, max(limits.lowerBound, finite)) * 10).rounded() / 10
    }
    return (normalize("sidebarWidth", 22, 10...60), normalize("editorWidth", 94, 50...100),
      normalize("previewWidth", 46, 10...90))
  }

  func updateNavigationButtons() {
    guard let navigationChrome else { return }
    let calendar = calendarWorkspace != nil
    let expanded = navigationExpanded, searching = !searchSidebar.view.isHidden
    func set(_ button: NSButton?, selected: Bool, title: String) {
      button?.state = selected ? .on : .off
      let title = NativeLanguage.text(title)
      button?.toolTip = title; button?.setAccessibilityLabel(title); button?.needsDisplay = true
    }
    set(workspacePaneButton, selected: !calendar && !searching, title: "显示目录")
    set(workspaceSearchButton, selected: !calendar && searching, title: !calendar && searching ? "显示目录" : "显示搜索")
    set(calendarButton, selected: calendar, title: "打开日历")
    let hidden = formatScroll?.isHidden == true
    set(formatPaneButton, selected: hidden, title: formatVisibilityChanged ? (hidden ? "显示工具栏" : "隐藏工具栏") : "切换工具栏")
    let title = navigationVisibilityChanged ? (expanded ? "隐藏侧边栏" : "显示侧边栏") : "切换侧边栏"
    navigationCollapseButton?.image = NavigationArtwork.images[expanded ? "collapse" : "expand"]
    set(navigationCollapseButton, selected: !expanded, title: title)
    navigationWidth.constant = expanded && !calendar ? 37 : 36
    navigationChrome.update(expanded: expanded)
  }

  @objc func selectNavigationDirectory() {
    if let calendarWorkspace { calendarWorkspace.close(); showWorkspacePane(); saveNavigationVisibility(true) }
    if !searchSidebar.view.isHidden { hideSearch(focusEditor: false) }
    window.makeFirstResponder(workspacePaneButton)
  }
  @objc func selectNavigationSearch() {
    if let calendarWorkspace {
      calendarWorkspace.close(); showWorkspacePane(); saveNavigationVisibility(true); showSearch()
    } else if !searchSidebar.view.isHidden {
      hideSearch(focusEditor: false); window.makeFirstResponder(workspaceSearchButton)
    } else if navigationExpanded { showSearch() }
    else { presentSearchPage(); window.makeFirstResponder(workspaceSearchButton) }
  }
  @objc func selectNavigationCalendar() {
    toggleCalendarWorkspace()
    window.makeFirstResponder(calendarButton)
  }
  @objc func toggleNavigationFormat() {
    toggleFormatPane()
    window.makeFirstResponder(formatPaneButton)
  }
  func saveNavigationVisibility(_ expanded: Bool) {
    navigationVisibilityChanged = true
    sidebarLayoutDefaults?.set(expanded ? "visible" : "hidden", forKey: "codex.sidebar.visibility.v1")
    updateNavigationButtons()
  }
  var navigationStops: [NSButton] {
    (navigationRail?.arrangedSubviews.compactMap { $0 as? NSButton } ?? []) + [formatPaneButton, settingsButton, navigationCollapseButton].compactMap { $0 }
  }
  var editorInputTarget: NSView? {
    if let editorWelcome { return editorWelcome.create }
    return focused ?? textViews.first
  }
  func navigationKey(_ event: NSEvent, button: FormatToolButton) -> Bool {
    guard button.window?.firstResponder === button,
      event.modifierFlags.intersection([.command,.control,.option]).isEmpty else { return false }
    let header = workspace == nil ? [workspaceOpenButton].compactMap { $0 } : workspaceHeaderButtons
    if event.type == .keyDown, let index = header.firstIndex(of: button) {
      if event.keyCode == 36 || event.keyCode == 76 {
        if !event.isARepeat { button.performClick(nil) }
        return true
      }
      if event.keyCode == 125 {
        let rows = tree.arrangedSubviews.compactMap { $0 as? WorkspaceRowButton }
        (rows.first(where: { $0.state == .on }) ?? rows.first)?.focusRow()
        return true
      }
      guard event.keyCode == 48 else { return false }
      let next = index + (event.modifierFlags.contains(.shift) ? -1 : 1)
      if header.indices.contains(next) { window.makeFirstResponder(header[next]) }
      else if next < 0 { window.makeFirstResponder(navigationCollapseButton) }
      else if let retry = workspaceRetryButton { retry.focusRow() }
      else { window.makeFirstResponder(editorInputTarget) }
      return true
    }
    guard navigationStops.contains(button) else { return false }
    switch event.keyCode {
    case 36, 76:
      if event.type == .keyDown { button.performClick(nil) }
      return true
    case 49:
      if event.type == .keyDown {
        armedNavigationButton = button; button.highlight(true)
      } else {
        button.highlight(false)
        if armedNavigationButton === button { armedNavigationButton = nil; button.performClick(nil) }
      }
      return true
    case 48 where event.type == .keyDown:
      armedNavigationButton?.highlight(false); armedNavigationButton = nil
      let back = event.modifierFlags.contains(.shift), controls = navigationStops
      let next = controls.firstIndex(of: button)! + (back ? -1 : 1)
      if controls.indices.contains(next) { window.makeFirstResponder(controls[next]) }
      else if back {
        window.makeFirstResponder(calendarWorkspace != nil ? detailToggleButton : newTabButton)
      } else if let calendarWorkspace { window.makeFirstResponder(calendarWorkspace.firstToolbarControl) }
      else if navigationExpanded {
        let target: NSView? = searchSidebar.view.isHidden ? (workspaceCreateButton?.isHidden == false ? workspaceCreateButton : workspaceOpenButton) : searchSidebar.input
        window.makeFirstResponder(target)
      } else { window.makeFirstResponder(editorInputTarget) }
      return true
    default: return false
    }
  }
  var workspaceRetryButton: WorkspaceRowButton? {
    guard workspace == nil else { return nil }
    return tree.arrangedSubviews.last as? WorkspaceRowButton
  }
}
