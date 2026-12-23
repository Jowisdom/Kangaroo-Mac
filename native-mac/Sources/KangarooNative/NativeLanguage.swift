import AppKit
import KangarooCore

enum NativeLanguage {
  static let key = "native.language.v1"
  static var current: String = {
    if NativeRuntime.checking { return "zh" }
    if NativeRuntime.safeMode { return Locale.preferredLanguages.first?.hasPrefix("en") == true ? "en" : "zh" }
    if let saved = NativeRuntime.preferences.string(forKey: key) { return saved == "en" ? "en" : "zh" }
    return windowMenuLanguage().hasPrefix("en") ? "en" : "zh"
  }()
  static let translations: [String: String] = {
    guard let file = NativeResources.file("English", extension: "json"),
      let data = try? Data(contentsOf: file),
      let entries = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
    return entries
  }()
  static func text(_ key: String) -> String {
    guard current == "en" else { return key }
    switch key {
    case "日历事项底色浓度 (%)": return "Calendar event tint (%)"
    case "数值越大，事项底色越浓。浅色主题和深色主题分别保存。": return "Higher values give events stronger colors. Light and dark themes have separate settings."
    case "新建附件": return "New Attachment"
    case "未命名.txt": return "Untitled.txt"
    case "回车创建 · Esc 取消": return "Return to create · Esc to cancel"
    case "拖入文件，或在右上角新建或导入。": return "Drop files here or use the buttons above to create or import files."
    case "粘贴为副本": return "Paste as Copy"
    case "从正文移除": return "Remove from Document"
    case "在访达中显示": return "Show in Finder"
    case "移到废纸篓": return "Move to Trash"
    default: break
    }
    if let exact = translations[key] { return exact }
    if key.hasSuffix("…") { return text(String(key.dropLast())) + "…" }
    if let split = key.range(of: " · ") { return text(String(key[..<split.lowerBound])) + key[split.lowerBound...] }
    if key.hasPrefix("段落格式：H") { return "Paragraph format: " + key.suffix(2) }
    return key
  }
  static func deleteTodoMessage(_ title: String) -> String {
    let name = title.isEmpty ? text("待办") : title
    return current == "en" ? "Delete “" + name + "” and its subtasks from the source document?"
      : "确定删除“" + name + "”吗？原文中的待办及其子待办也会被删除。"
  }
  static func translateMenu(_ menu: NSMenu) {
    guard current == "en" else { return }
    menu.title = text(menu.title)
    for item in menu.items {
      item.title = text(item.title)
      if let child = item.submenu, child !== NSApp.servicesMenu { translateMenu(child) }
    }
  }
}

extension NativeApp {
  func refreshLanguage() {
    documentFind.refreshLanguage()
    writingFocus?.update(current)
    for button in Array(formatButtons.values) + workspaceHeaderButtons +
      [workspaceOpenButton, settingsButton, attachmentNewFileButton, attachmentAddButton, newTabButton].compactMap({ $0 as? FormatToolButton }) {
      if let key = button.labelKey { button.applyLabel(key) }
    }
    newTabButton?.setAccessibilityLabel(NativeLanguage.text("新建标签页"))
    navigationChrome?.setAccessibilityLabel(NativeLanguage.text("左侧导航"))
    todoHeading?.stringValue = NativeLanguage.text("待办")
    todoModeControl?.setAccessibilityLabel(NativeLanguage.text("待办查看方式"))
    for (button, key) in zip(todoModeControl?.buttons ?? [], ["按文档","按日期"]) {
      button.title = NativeLanguage.text(key)
      button.setAccessibilityLabel(button.title)
    }
    (todayAddButton as? FormatToolButton)?.applyLabel("新增今日全天待办")
    (addTodayField?.superview as? TodayTodoForm)?.updateLanguage()
    if visibleDetailPanel == .pomodoro { pomodoroPane.refresh() }
    calendarWorkspace?.updateLanguage()
    trashPanel?.updateLanguage()
    calendarStatusItem?.button?.toolTip = NativeLanguage.text("Kangaroo · 后台提醒")
    for (item, key) in zip(calendarStatusMenu?.items ?? [], ["打开 Kangaroo","退出 Kangaroo"]) {
      item.title = NativeLanguage.text(key)
    }
    updatePaneButtons()
    refreshFormatTools()
    searchSidebar.input.placeholderString = NativeLanguage.text("搜索标题、正文、待办、附件")
    searchSidebar.input.font = typography.ui(13)
    searchSidebar.updateScope()
    attachmentTitle?.stringValue = NativeLanguage.text("附件")
    attachmentTitle?.font = typography.ui(13, bold: true)
  }
}
