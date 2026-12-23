import AppKit
import KangarooCore

enum TextBundleDecision { case existing, newCopy, cancel }

extension NativeApp {
  static let textBundleRegistryKey = "kangaroo.textbundle.imports.v1"

  func rememberImports(_ urls: [URL]) {
    guard let defaults = sidebarLayoutDefaults else { return }
    var entries = defaults.dictionary(forKey: Self.textBundleRegistryKey) as? [String: String] ?? [:]
    for url in urls {
      guard let path = try? BundleStore.safeURL("manifest.json", in: url),
        let data = try? Data(contentsOf: path),
        let manifest = try? JSONDecoder().decode(JSONValue.self, from: data) else { continue }
      let source = manifest["textbundleImport"]["sourcePath"].string
      if source.hasPrefix("/") { entries[URL(fileURLWithPath: source).standardizedFileURL.path] = url.path }
    }
    defaults.set(entries, forKey: Self.textBundleRegistryKey)
  }

  func textBundleTarget(_ source: URL, choose: (URL) -> TextBundleDecision) throws -> URL? {
    let original = source.standardizedFileURL
    let entry = sidebarLayoutDefaults?.dictionary(forKey: Self.textBundleRegistryKey)?[original.path] as? String
    if let previous = TextBundleSource.previousCopy(of: original, registered: entry.map { URL(fileURLWithPath: $0) }) {
      if try TextBundleSource.digest(of: original) == previous.digest { return previous.url }
      switch choose(previous.url) {
      case .existing: return previous.url
      case .cancel: return nil
      case .newCopy: break
      }
    }
    let named = original.pathExtension.lowercased() == "textbundle"
    let stem = named ? original.deletingPathExtension().lastPathComponent : original.lastPathComponent
    var target = named ? LegacyImport.suggestedDestination(for: original)
      : uniqueWorkspaceTarget(original.deletingLastPathComponent(), stem: stem, ext: "kangaroo")
    if !FileManager.default.isWritableFile(atPath: original.deletingLastPathComponent().path) {
      let panel = NSOpenPanel()
      panel.title = NativeLanguage.text("选择导入位置")
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      guard panel.runModal() == .OK, let folder = panel.url else { return nil }
      target = uniqueWorkspaceTarget(folder, stem: stem, ext: "kangaroo")
    }
    try requireOutsideDrafts(target)
    let url = try LegacyImport.importDocument(from: original, to: target).url
    rememberImports([url])
    return url
  }

  func openTextBundle(_ source: URL) throws -> URL? {
    try textBundleTarget(source) { existing in
      let alert = NSAlert()
      let english = NativeLanguage.current == "en"
      alert.messageText = english ? "The TextBundle has changed" : "TextBundle 源文件已更改"
      let name = existing.lastPathComponent
      alert.informativeText = english
        ? "Open \(name) or import a new copy? Both the source and your existing copy will be kept."
        : "打开已有的“\(name)”，或将更新后的源文件导入为新副本。两份原文件都会保留。"
      alert.addButton(withTitle: english ? "Open Existing" : "打开已有副本")
      alert.addButton(withTitle: english ? "Import New Copy" : "导入新副本")
      alert.addButton(withTitle: NativeLanguage.text("取消")).keyEquivalent = "\u{1b}"
      switch alert.runModal() {
      case .alertFirstButtonReturn: return .existing
      case .alertSecondButtonReturn: return .newCopy
      default: return .cancel
      }
    }
  }
}
