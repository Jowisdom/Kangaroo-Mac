import AppKit
import KangarooCore

/// Both entry points apply a global policy and clean the active bins immediately.
enum TrashRetention {
  static func confirm(_ days: Int, replacing previous: Int?, using confirmation: ((String) -> Bool)?) -> Bool {
    guard TrashStore.retentionChoices.contains(days) else { return false }
    let currentDays = previous ?? 0
    guard days > 0, currentDays == 0 || days < currentDays else { return true }
    let english = NativeLanguage.current == "en"
    let warning = english
      ? "This applies to all workspaces. Items in the Recycle Bin for \(days) days or longer can be permanently deleted as soon as you save. This cannot be undone."
      : "此设置对所有工作空间生效。保存后，在回收站中已满 \(days) 天的项目可能会立即被永久删除，无法撤销。"
    if let confirmation { return confirmation(warning) }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = english ? "Delete items after \(days) days in the Recycle Bin?" : "回收站项目满 \(days) 天后自动清理？"
    alert.informativeText = warning
    alert.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\r"
    let apply = alert.addButton(withTitle: english ? "Apply and Clean Up" : "应用并清理")
    apply.hasDestructiveAction = true
    apply.keyEquivalent = ""
    return alert.runModal() == .alertSecondButtonReturn
  }
}

extension NativeApp {
  static let trashSettingsKey = "codex.trash.settings.v1"
  var configuredTrashRetention: Int? {
    // The legacy fallback is 30 days. A missing or damaged preference is not consent to delete.
    guard let days = trashPreferences.dictionary(forKey: Self.trashSettingsKey)?["retentionDays"] as? Int,
      TrashStore.retentionChoices.contains(days) else { return nil }
    return days
  }
  func saveTrashRetention(_ days: Int) {
    guard TrashStore.retentionChoices.contains(days) else { return }
    trashPreferences.set(["retentionDays": days], forKey: Self.trashSettingsKey)
    trashPanel?.updateRetention(days)
    cleanupKnownTrashRoots()
  }
  func cleanupKnownTrashRoots() {
    // Until Electron preferences are migrated, require saving this preference
    // once. In particular, never turn an old "keep forever" bin into 30-day expiry.
    guard let days = configuredTrashRetention, days > 0 else { return }
    var roots = Set<URL>()
    if let workspace { roots.insert(workspace.standardizedFileURL.resolvingSymlinksInPath()) }
    if let session = current, !session.isUntitled {
      roots.insert(TrashStore.root(for: session.store.url, workspace: workspace))
    }
    for root in roots {
      do { try TrashStore(root: root).cleanup(retentionDays: days) } catch {
        updateDocumentStatus(error.localizedDescription)
      }
    }
  }
}
