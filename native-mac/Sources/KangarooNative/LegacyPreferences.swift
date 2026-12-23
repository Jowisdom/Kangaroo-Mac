import AppKit
import KangarooCore

enum LegacyPreferences {
  static let cache = "native.legacy.cache.v1"
  static let pending = "native.legacy.import.v1"
  static let plain: [String: [String]] = [
    "codex.sidebar.visibility.v1": ["visible", "hidden"],
    "codex.toolbar.visibility.v1": ["visible", "hidden"],
    "codex.timeline.visibility.v1": ["open", "closed"]
  ]
  static let json = [EditorTypography.key, MediaPosition.key, AppPreferences.featureKey,
    AppPreferences.layoutKey, NativeApp.detailLayoutKey, "codex.sidebar.rail.order.v1",
    "codex.rightSidebar.rail.order.v1", PomodoroTimer.historyKey, PomodoroTimer.stateKey,
    CalendarReminders.storageKey]
  static let keys = Set(json + Array(plain.keys) + ["codex.app.language.v1", "codex.theme.settings.v1",
    "codex.workspace.root.v1", "codex.editor.tabs.pinned.v1", "kangaroo.outline.settings.v1",
    "codex.todo.panel.v1", "codex.workspace.tree.sort.v1", CalendarWorkspace.preference])

  static func convert(_ source: [String: String]) throws -> [String: Any] {
    var values: [String: Any] = [:]
    func object(_ key: String) -> Any? {
      guard let value = source[key] else { return nil }
      return try? JSONSerialization.jsonObject(with: Data(value.utf8))
    }
    func path(_ value: String) -> Bool { value.hasPrefix("/") && value != "/" && !value.contains("\0") }
    for key in json where object(key) != nil { values[key] = source[key] }
    for (key, options) in plain {
      if let value = source[key], options.contains(value) { values[key] = value }
    }
    if let id = source["codex.theme.settings.v1"], ThemePalette.all.contains(where: { $0.id == id }) {
      values[NativeTheme.preference] = id
    }
    if let lang = source["codex.app.language.v1"], ["en","zh","zh-CN"].contains(lang) {
      values[NativeLanguage.key] = lang == "en" ? "en" : "zh"
    }
    if let root = source["codex.workspace.root.v1"], path(root) {
      values[NativeApp.workspacePreference] = root
    }
    if let pins = object("codex.editor.tabs.pinned.v1") as? [String] {
      var seen = Set<String>()
      let paths = pins.filter { path($0) && seen.insert($0).inserted }
      if !paths.isEmpty { values[NativeApp.pinnedTabsKey] = paths }
    }
    if let outline = object("kangaroo.outline.settings.v1") as? [String: Any] {
      values[OutlineAppearance.preference] = try JSONEncoder().encode(OutlineAppearance(
        opacity: Int(number(outline["opacity"], 82, 0...100).rounded()),
        height: Int(number(outline["height"], 100, 25...100).rounded()),
        lineLength: Int(number(outline["lineLength"], 100, 50...200).rounded())))
    }
    if let calendar = object(CalendarWorkspace.preference) as? [String: String] {
      values[CalendarWorkspace.preference] = calendar
    }
    if let todo = object("codex.todo.panel.v1") as? [String: Any] {
      values["todo.view"] = todo["view"] as? String == "date" ? "date" : "document"
      values["todo.dateFilter"] = TodoDateFilter(rawValue: todo["dateFilter"] as? String ?? "")?.rawValue ?? "today"
      values["todo.sortByStatus"] = todo["sort"] as? String == "status"
      values["todo.hideCompleted"] = todo["hideCompleted"] as? Bool ?? false
    }
    if let sort = object("codex.workspace.tree.sort.v1") as? [String: Any],
      let roots = sort["roots"] as? [String: [String: Any]] {
      for (root, info) in roots where path(root) {
        let modes = (info["sortModes"] as? [String: String] ?? [:]).compactMapValues(WorkspaceSortMode.init(rawValue:))
        let orders = info["manualOrders"] as? [String: [String]] ?? [:]
        values[NativeApp.workspaceOrderPreference + root] = try JSONEncoder().encode(
          WorkspaceFolderOrder(modes: modes, entries: orders))
      }
    }
    return values
  }

  // Defer activation so closing a live session cannot overwrite the imported pins
  // or timer. Keep the raw input restricted to our allowlist even on restart.
  static func applyPending(_ defaults: UserDefaults) throws {
    guard let request = defaults.dictionary(forKey: pending),
      let source = request["values"] as? [String: String] else { return }
    var values = try convert(source)
    if let path = request["cache"] as? String { values[cache] = path }
    for (key, value) in values where request["replace"] as? Bool == true || defaults.object(forKey: key) == nil {
      defaults.set(value, forKey: key)
    }
    defaults.removeObject(forKey: pending)
  }
}

extension NativeApp {
  @objc func importLegacySettings() {
    let panel = NSOpenPanel(), en = NativeLanguage.current == "en"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.directoryURL = LegacyDatabase.defaultCacheDirectory.deletingLastPathComponent()
    panel.message = en ? "Quit the old app first. Select its Kangaroo profile folder containing Local Storage." :
      "请先退出旧版，选择包含 Local Storage 的 Kangaroo 用户数据目录。"
    guard panel.runModal() == .OK, let root = panel.url else { return }
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { try LegacyLocalStorage.read(root.appendingPathComponent("Local Storage/leveldb"),
        keys: LegacyPreferences.keys) }
      DispatchQueue.main.async {
        do {
          let source = try result.get()
          let values = try LegacyPreferences.convert(source)
          var request: [String: Any] = ["values":source]
          let cache = root.appendingPathComponent("workspace-indexes")
          if (try? cache.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { request["cache"] = cache.path }
          guard !values.isEmpty || request["cache"] != nil else {
            throw BundleFailure(en ? "No compatible settings found." : "没有找到可导入的设置。")
          }
          let dialog = NSAlert()
          dialog.messageText = en ? "Import settings on next launch?" : "下次启动时导入旧版设置？"
          dialog.informativeText = (en ? "Settings found: \(values.count). Includes saved tabs, workspace and history when present. Trash retention stays unchanged." :
            "找到 \(values.count) 项设置，可能包括固定标签、工作空间和番茄钟记录。回收站清理期限保持不变。")
            + "\n" + (source["codex.workspace.root.v1"] ?? root.path)
          dialog.addButton(withTitle: en ? "Fill missing" : "只补缺失项")
          dialog.addButton(withTitle: en ? "Replace matching" : "覆盖对应项")
          dialog.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\u{1b}"
          let choice = dialog.runModal()
          guard choice == .alertFirstButtonReturn || choice == .alertSecondButtonReturn else { return }
          request["replace"] = choice == .alertSecondButtonReturn
          UserDefaults.standard.set(request, forKey: LegacyPreferences.pending)
          self.status.stringValue = en ? "Settings queued. Quit and reopen Kangaroo Native to apply." : "设置已暂存，退出并重新打开原生版后生效。"
        } catch { self.show(error) }
      }
    }
  }
}
