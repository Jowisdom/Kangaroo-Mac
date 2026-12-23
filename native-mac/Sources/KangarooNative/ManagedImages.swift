import Foundation
import KangarooCore

/// Only the dedicated image bucket belongs to the editor. A regular attachment,
/// a TextBundle resource or a Markdown sibling can be intentionally unlinked.
enum ManagedImages {
  static let directory = "attachments/images"

  // File URLs, encoded links and references in nested content must protect the
  // same file as an image node. Be conservative on case-sensitive volumes too.
  static func references(in document: JSONValue, root: URL) -> Set<String> {
    var paths = Set<String>()
    func add(_ value: String) {
      guard !value.isEmpty else { return }
      let href = String(value.prefix { $0 != "?" && $0 != "#" })
      guard let url = AttachmentReferences.fileURL(href, root: root) else { return }
      paths.insert(url.standardizedFileURL.path.lowercased())
    }
    func visit(_ node: JSONValue) {
      let attrs = node["attrs"]
      add(attrs["src"].string)
      add(attrs["href"].string)
      for mark in node["marks"].array where mark.type == "link" { add(mark["attrs"]["href"].string) }
      for child in node.children { visit(child) }
    }
    visit(document)
    return paths
  }

  /// Run on the save worker after the document commit. Cleanup is best effort:
  /// an unavailable recycle bin must never turn a successful write into a retry.
  static func recycle(in store: BundleStore, workspace: URL?,
    observed: [String: AttachmentFileID]) -> [String: TrashItem] {
    let root = store.url
    guard !store.isMarkdownFile, store.warning == nil, root.pathExtension.lowercased() == "kangaroo",
      let folder = try? BundleStore.safeURL(directory, in: root),
      let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path), !names.isEmpty
    else { return [:] }
    let used = references(in: store.originalDocument, root: root)
    let protected = Set(store.manifest["protectedAttachments"].array.map { $0.string.lowercased() })
    guard !used.contains(folder.path.lowercased()), !protected.contains("images") else { return [:] }
    // Finder can rename a referenced file before the directory watcher has
    // repaired the link. Preserve the observed file under its new name too.
    let liveIDs = Set(observed.compactMap { path, id in
      used.contains(root.appendingPathComponent(path).path.lowercased()) ? id : nil
    })
    var candidates = [String: MediaFileState]()
    for name in names where !name.hasPrefix(".") && AttachmentNames.isImageFilename(name) {
      let path = directory + "/" + name
      guard !used.contains(folder.appendingPathComponent(name).path.lowercased()),
        !protected.contains(path.lowercased()), !protected.contains("images/" + name.lowercased()),
        let url = try? BundleStore.safeURL(path, in: root),
        let state = MediaFileState(url), !state.directory, state.unique, !liveIDs.contains(state.id) else { continue }
      candidates[path] = state
    }
    guard !candidates.isEmpty else { return [:] }

    var moved = [String: TrashItem]()
    var error: NSError?
    NSFileCoordinator().coordinate(writingItemAt: root, options: .forMerging, error: &error) { coordinated in
      guard coordinated.standardizedFileURL.path == root.path,
        let disk = try? store.verifiedDiskVersion(), disk.manifest == store.manifest,
        disk.originalDocument == store.originalDocument else { return }
      let trash = TrashStore(root: TrashStore.root(for: root, workspace: workspace))
      for (path, expected) in candidates {
        guard let url = try? BundleStore.safeURL(path, in: root), MediaFileState(url) == expected else { continue }
        do { moved[path] = try trash.trashAttachment(path, bundle: store) }
        catch { NSLog("Could not recycle unused image: %@", error.localizedDescription) }
      }
    }
    return moved
  }
}

extension Session {
  // Text undo restores the corresponding files in the same step. Never
  // overwrite a new file, or restore into the old bundle after Save As.
  func restoreManagedImages(in document: JSONValue) {
    guard !recycledImages.isEmpty else { return }
    let used = ManagedImages.references(in: document, root: store.url)
    let paths = recycledImages.keys.filter { used.contains(store.url.appendingPathComponent($0).path.lowercased()) }
    restoreManagedImages(at: paths)
  }

  func restoreManagedImages(at paths: [String]) {
    for path in paths {
      guard let item = recycledImages[path],
        let destination = try? BundleStore.safeURL(path, in: store.url),
        destination.resolvingSymlinksInPath().path == URL(fileURLWithPath: item.originalPath).resolvingSymlinksInPath().path
      else { continue }
      if !FileManager.default.fileExists(atPath: destination.path) {
        let trash = TrashStore(root: URL(fileURLWithPath: item.metadata["rootPath"].string))
        do { try trash.restore(item) }
        catch { NSLog("Could not restore recycled image: %@", error.localizedDescription); continue }
      }
      recycledImages.removeValue(forKey: path)
    }
  }
}

extension NativeApp {
  func recordRecycledImages(_ items: [String: TrashItem], session: Session) {
    guard !items.isEmpty else { return }
    session.recycledImages.merge(items) { _, latest in latest }
    // Undo may have raced the last part of an asynchronous save.
    if session.document != session.store.originalDocument { session.restoreManagedImages(in: session.document) }
    trashPanel?.reload()
  }
}
