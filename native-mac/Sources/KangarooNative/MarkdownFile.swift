import AppKit
import KangarooCore

extension NativeApp {
  /// v3 accepts a folder containing a single Markdown file, except when the
  /// folder has its own document package identity.
  func standaloneMarkdownURL(_ input: URL) throws -> URL? {
    let url = input.standardizedFileURL
    let ext = url.pathExtension.lowercased()
    guard !["kangaroo","textbundle"].contains(ext) else { return nil }
    let fm = FileManager.default
    var directory: ObjCBool = false
    guard fm.fileExists(atPath: url.path, isDirectory: &directory) else { return nil }
    if !directory.boolValue { return LegacyImport.markdownExtensions.contains(ext) ? url : nil }
    guard !WorkspaceFiles.isBundle(url),
      !["document.json","info.json","manifest.json"].contains(where: {
        fm.fileExists(atPath: url.appendingPathComponent($0).path)
      }) else { return nil }
    let files = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey]).filter {
      LegacyImport.markdownExtensions.contains($0.pathExtension.lowercased())
        && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
    return files.count == 1 ? files[0] : nil
  }

  func importMarkdownTab(_ session: Session) throws {
    guard let workspace else { throw BundleFailure(NativeLanguage.text("请先打开工作空间文件夹。")) }
    guard sessions.contains(where: { $0 === session }), session.store.isMarkdownFile else { return }
    try requireAutomaticSaveFinished(session)
    if current === session { focused?.unmarkText() }
    let folder = try workspaceDirectory(workspace)
    let target = uniqueWorkspaceTarget(folder, stem: session.title, ext: "kangaroo")
    let copy = try session.store.importMarkdownCopy(session.document, to: target, resources: session.stagedTree)
    recordWorkspaceArrival(copy.url)
    open(copy.url)
    reloadWorkspaceTree(reveal: copy.url)
  }
}
