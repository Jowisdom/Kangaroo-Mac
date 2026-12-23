import AppKit
import KangarooCore

/// Shared by all search sidebars. Only the explicit opt-in persists. Safe
/// mode and compatibility drivers must never consult the real index.
final class WorkspaceSearchSettings {
  static let shared = WorkspaceSearchSettings()
  static let changed = Notification.Name("Kangaroo.searchIndexChanged")
  private let enabledKey = "native.workspaceSearchIndexEnabled"
  private let pendingKey = "native.workspaceSearchIndexPendingRemoval"
  private let directory: URL?
  private let preferences: UserDefaults?
  private let removal = DispatchGroup()
  private(set) var store: SearchIndexStore?
  private(set) var clearing = false, retry = false
  var available: Bool { directory != nil }

  private convenience init() {
    guard !NativeRuntime.checking, !NativeRuntime.safeMode,
      let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    else {
      self.init(directory: nil, preferences: nil)
      return
    }
    self.init(directory: folder.appendingPathComponent("com.wisdom.kangaroo.native-preview.search", isDirectory: true),
      preferences: NativeRuntime.preferences)
  }

  init(directory: URL?, preferences: UserDefaults?) {
    self.directory = directory
    self.preferences = preferences
    guard let directory, let preferences else { return }
    if preferences.bool(forKey: pendingKey) { disable() }
    else if let grant = preferences.string(forKey: enabledKey), UUID(uuidString: grant) != nil {
      store = authorizedStore(directory, preferences, grant)
    }
  }

  private func authorizedStore(_ directory: URL, _ defaults: UserDefaults, _ grant: String) -> SearchIndexStore {
    let key = enabledKey, pending = pendingKey
    return SearchIndexStore(directory: directory) {
      // Refresh the shared preference domain on the search worker before a
      // scan or a database reopen, even if another process opted out.
      defaults.synchronize() && defaults.string(forKey: key) == grant && !defaults.bool(forKey: pending)
    }
  }

  func enable() {
    guard let directory, let preferences, store == nil, !clearing, !retry else { return }
    let grant = UUID().uuidString
    preferences.set(grant, forKey: enabledKey)
    store = authorizedStore(directory, preferences, grant)
    NotificationCenter.default.post(name: Self.changed, object: self)
  }

  func disable() {
    guard let directory, let preferences, !clearing else { return }
    let previous = store ?? SearchIndexStore(directory: directory)
    store = nil
    clearing = true
    retry = false
    preferences.set(true, forKey: pendingKey)
    preferences.removeObject(forKey: enabledKey)
    removal.enter()
    NotificationCenter.default.post(name: Self.changed, object: self)
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      defer { removal.leave() }
      _ = preferences.synchronize()
      let erased = (try? previous.erase()) != nil
      if erased {
        preferences.removeObject(forKey: pendingKey)
        _ = preferences.synchronize()
      }
      DispatchQueue.main.async { [self] in
        clearing = false
        retry = !erased
        NotificationCenter.default.post(name: Self.changed, object: self)
      }
    }
  }

  /// Wait only for local removal, never for UI callbacks or workspace I/O.
  func finishPendingRemoval() { removal.wait() }
}

extension SearchSidebar {
  func configureIndexButton() {
    let settings = WorkspaceSearchSettings.shared
    indexButton.bezelStyle = .inline
    indexButton.isBordered = false
    indexButton.font = .systemFont(ofSize: 11)
    indexButton.imagePosition = .imageLeading
    indexButton.imageScaling = .scaleProportionallyDown
    indexButton.alignment = .left
    indexButton.contentTintColor = .secondaryLabelColor
    indexButton.cell?.lineBreakMode = .byTruncatingTail
    indexButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    indexButton.target = self
    indexButton.action = #selector(changeIndexSetting)
    NotificationCenter.default.addObserver(self, selector: #selector(indexSettingChanged),
      name: WorkspaceSearchSettings.changed, object: settings)
    updateIndexButton()
  }

  @objc private func indexSettingChanged() {
    updateIndexButton()
    let settings = WorkspaceSearchSettings.shared
    guard settings.clearing || settings.store != nil else { return }
    workspaceChanged()
    resumeSearch()
  }

  func updateIndexButton(_ status: WorkspaceSearchIndex.Scan? = nil) {
    let settings = WorkspaceSearchSettings.shared
    let en = NativeLanguage.current == "en"
    let enabled = settings.store != nil
    let title: String, detail: String
    if !settings.available {
      title = en ? "Local index off" : "本机索引已关闭"
      detail = en ? "Local indexing is unavailable in this mode." : "当前模式不使用本机索引。"
    } else if settings.clearing {
      title = en ? "Clearing index…" : "正在清除索引…"
      detail = title
    } else if settings.retry {
      title = en ? "Retry clearing index" : "重试清除索引"
      detail = en ? "Indexing stopped. Click to retry deleting the local cache." : "已停用索引。点击重试删除本机缓存。"
    } else if enabled {
      title = en ? "Local index on" : "本机索引已开启"
      detail = en ? "Click to turn off indexing and clear saved text." : "点击关闭索引并清除已缓存的正文。"
    } else {
      title = en ? "Local index off" : "本机索引已关闭"
      detail = en ? "Speed up future workspace searches on this Mac." : "开启后可加快下次启动后的工作空间搜索。"
    }
    var extra = ""
    var warning = ""
    if let status, enabled {
      extra = en ? "Reused \(status.reused), added \(status.written)." : "本次复用 \(status.reused) 篇，新增 \(status.written) 篇。"
      if status.cacheFailed || status.limited {
        warning = status.limited ? (en ? "Index full" : "索引已满") : (en ? "Index unavailable" : "索引不可用")
        extra = en ? "Searching the original files. " + extra : "已继续搜索原文件。" + extra
      }
    }
    indexButton.isEnabled = settings.available && !settings.clearing
    indexButton.title = warning.isEmpty ? title : warning
    indexButton.toolTip = [extra, detail].filter { !$0.isEmpty }.joined(separator: " ")
    indexButton.setAccessibilityLabel(indexButton.title)
    indexButton.image = NSImage(systemSymbolName: warning.isEmpty ? "internaldrive" : "exclamationmark.triangle",
      accessibilityDescription: nil)
  }

  @objc private func changeIndexSetting() {
    let settings = WorkspaceSearchSettings.shared
    guard settings.available, !settings.clearing, let window = view.window else { return }
    pendingActivation = false
    if settings.retry { settings.disable(); return }
    let enable = settings.store == nil, en = NativeLanguage.current == "en"
    let alert = NSAlert()
    if enable {
      alert.messageText = en ? "Speed up workspace searches on this Mac?" : "在这台 Mac 上加快工作空间搜索？"
      alert.informativeText = en
        ? "Indexing stores searchable text from saved notes in all workspaces on this Mac, unencrypted, up to 96 MB. Drafts, unsaved edits and queries are excluded. Turn it off anytime to clear the index."
        : "开启后，所有工作空间中已保存笔记的可搜索文字会以明文缓存在本机，最多 96 MB。草稿、未保存的修改和搜索词不会写入索引。关闭即可清除。"
      alert.addButton(withTitle: en ? "Enable Index" : "开启索引")
    } else {
      alert.messageText = en ? "Turn off and clear the local index?" : "关闭并清除本机索引？"
      alert.informativeText = en
        ? "This removes cached text for all workspaces. Notes stay untouched and search remains available."
        : "将清除所有工作空间已缓存的正文。笔记保持原样，仍可正常搜索。"
      alert.addButton(withTitle: en ? "Turn Off and Clear" : "关闭并清除")
    }
    alert.addButton(withTitle: en ? "Cancel" : "取消")
    alert.beginSheetModal(for: window) { response in
      guard response == .alertFirstButtonReturn else { return }
      if enable { settings.enable() }
      else { settings.disable() }
    }
  }
}
