import AppKit

extension NativeApp {
  static let detailLayoutKey = "codex.rightSidebar.layout.v1"
  var sidebarLayoutDefaults: UserDefaults? {
    // UI smoke processes inject their own suite when exercising preference writes.
    if NativeRuntime.checking && todoPreferences === UserDefaults.standard {
      return nil
    }
    return todoPreferences
  }
  func restoreDetailLayout() {
    documentSplit.detailPercent = 24
    guard let raw = sidebarLayoutDefaults?.string(forKey: Self.detailLayoutKey),
      let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
      let value = object["width"]
    else { return }
    let number: Double?
    switch value {
    case let n as NSNumber: number = n.doubleValue
    case let s as String:
      let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
      number = text.isEmpty ? 0 : Double(text)
    case is NSNull: number = 0
    default: number = nil
    }
    if let number, number.isFinite {
      documentSplit.detailPercent = (min(50, max(10, number)) * 10).rounded() / 10
    }
  }
  func saveDetailLayout(visibilityChanged: Bool) {
    guard let defaults = sidebarLayoutDefaults else { return }
    let open = visibleDetailPanel != nil
    if let data = try? JSONSerialization.data(withJSONObject: [
      "width": documentSplit.detailPercent, "visible": open,
    ]) {
      defaults.set(String(decoding: data, as: UTF8.self), forKey: Self.detailLayoutKey)
    }
    if visibilityChanged {
      defaults.set(open ? "open" : "closed", forKey: "codex.timeline.visibility.v1")
    }
  }
}
