import Foundation
import KangarooCore

/// Only meaningful on the volume that owns the bundle. A file number alone
/// can be reused after deletion. Size and modification time change on edit.
struct AttachmentFileID: Codable, Hashable {
  let number: UInt64
  let created: Int
  let nanos: Int
  let directory: Bool

  init(_ info: stat) {
    number = info.st_ino
    created = info.st_birthtimespec.tv_sec
    nanos = info.st_birthtimespec.tv_nsec
    directory = info.st_mode & S_IFMT == S_IFDIR
  }
}

/// Local, per-bundle observations. Never write a manifest or make a note dirty
/// merely to remember the file numbers of its attachments.
final class AttachmentLocations {
  private var root: URL?
  private var indexURL: URL?
  private var volume = fsid_t()
  private var device: dev_t = 0
  private var saved = [String: AttachmentFileID]()
  private(set) var files = [String: AttachmentFileID]()
  private(set) var blocked = Set<String>()
  var pendingSave = false

  private func bind(_ store: BundleStore) {
    guard root != store.url else { return }
    prepareIndex(at: store.url, documentID: store.manifest["documentId"].string)
    if let file = indexURL, let data = try? Data(contentsOf: file),
      let previous = try? PropertyListDecoder().decode([String: AttachmentFileID].self, from: data) {
      files = previous
      saved = previous
    }
  }

  private func prepareIndex(at url: URL, documentID: String) {
    root = url
    indexURL = nil
    files.removeAll()
    saved.removeAll()
    blocked.removeAll()
    pendingSave = false
    var info = stat(), fs = statfs()
    guard lstat(url.path, &info) == 0, statfs(url.path, &fs) == 0,
      info.st_mode & S_IFMT == S_IFDIR else { return }
    device = info.st_dev
    volume = fs.f_fsid
    let volumeID = (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
      ?? "device-\(device)"
    let folder: URL
    if NativeRuntime.checking {
      folder = ProcessInfo.processInfo.environment["KANGAROO_ATTACHMENT_TEST_INDEX"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory.appendingPathComponent("KangarooAttachmentTests")
    } else {
      guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      else { return }
      folder = support.appendingPathComponent("Kangaroo/AttachmentLocations")
    }
    let born = info.st_birthtimespec
    let key = "\(volumeID):\(info.st_ino):\(born.tv_sec):\(born.tv_nsec):\(documentID)"
    indexURL = folder.appendingPathComponent(BundleStore.hash(Data(key.utf8)) + ".plist")
  }

  // Older cards can carry a device/file number but no local index. Only
  // bootstrap a missing path from consistent IDs in the saved document. A
  // reused inode whose creation postdates the document is not evidence.
  private func recoverLegacyIDs(_ store: BundleStore, paths: Set<String>) {
    var numbers = [String: Set<String>]()
    func collect(_ node: JSONValue) {
      if ["kangarooAttachment", "kangarooVideo", "kangarooPdf", "image"].contains(node.type) {
        let attrs = node["attrs"]
        let value = attrs["identity"].string
        if !value.isEmpty, let path = try? DocumentAssets.relativePath(attrs[node.type == "image" ? "src" : "href"].string),
          paths.contains(path), files[path] == nil {
          numbers[path, default: []].insert(value)
        }
      }
      for child in node.children { collect(child) }
    }
    collect(store.originalDocument)
    let documentFile = store.manifest["document"]["file"].string
    var info = stat()
    guard !numbers.isEmpty, let documentURL = try? BundleStore.safeURL(documentFile, in: store.url),
      lstat(documentURL.path, &info) == 0 else { return }
    let written = info.st_mtimespec
    let canonical = store.url.resolvingSymlinksInPath().standardizedFileURL
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    for (path, values) in numbers {
      guard values.count == 1, let value = values.first, value.hasPrefix("\(device):"),
        let number = UInt64(value.dropFirst("\(device):".count)), number > 0,
        let source = try? BundleStore.safeURL(path, in: store.url),
        !FileManager.default.fileExists(atPath: source.path),
        fsgetpath(&buffer, buffer.count, &volume, number) > 0 else { continue }
      let target = URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL
      guard let relative = WorkspaceFiles.relative(target, to: canonical), relative.hasPrefix("attachments/"),
        let safe = try? BundleStore.safeURL(relative, in: store.url),
        let state = MediaFileState(safe), state.identity == value, state.id.created > 0,
        (state.id.created, state.id.nanos) <= (written.tv_sec, written.tv_nsec) else { continue }
      files[path] = state.id
    }
  }

  private func persist(_ snapshot: [String: AttachmentFileID]) {
    guard let indexURL, snapshot != saved else { return }
    do {
      try FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try PropertyListEncoder().encode(snapshot).write(to: indexURL, options: .atomic)
      saved = snapshot
    } catch {
      NSLog("Could not persist attachment locations: %@", error.localizedDescription)
    }
  }

  static func paths(_ document: JSONValue) -> Set<String> {
    let paths = try? DocumentAssets.references(in: document.children, allowExternal: true)
    return (paths ?? []).filter { $0.hasPrefix("attachments/") }
  }

  // Newly imported files have no disk identity until the save transaction
  // publishes them. Only probe those paths, not every asset on every keystroke.
  func committed(_ paths: Set<String>, store: BundleStore, staged: AssetTree) {
    guard store.warning == nil, !store.isMarkdownFile, !paths.isEmpty || !saved.isEmpty else { return }
    bind(store)
    var snapshot = [String: AttachmentFileID]()
    for path in paths {
      if let known = files[path], staged.files[path] == nil, !staged.directories.contains(path) {
        snapshot[path] = known
      } else if let url = try? BundleStore.safeURL(path, in: store.url),
        let state = MediaFileState(url), state.device == device {
        files[path] = state.id
        snapshot[path] = state.id
      }
    }
    persist(snapshot)
  }

  func observe(_ session: Session, paths: Set<String>, rendered: [NativeMediaCard]) {
    guard session.store.warning == nil, !session.store.isMarkdownFile, !session.isUntitled,
      !paths.isEmpty || !files.isEmpty else { return }
    bind(session.store)
    let base = session.store.url
    var remaining = paths.subtracting(blocked)
    var next = files.filter { paths.contains($0.key) }
    for card in rendered {
      guard let path = card.attachmentPath, remaining.contains(path),
        let state = card.fileState, state.device == device,
        card.url?.path == base.appendingPathComponent(path, isDirectory: state.directory).path else { continue }
      next[path] = state.id
      remaining.remove(path)
    }
    for path in remaining {
      if let url = try? BundleStore.safeURL(path, in: base), let state = MediaFileState(url),
        state.device == device { next[path] = state.id }
    }
    files = next
    // Retain the last committed mapping until the new document is safely on disk.
    if next != saved && !session.dirty { persist(next) }
  }

  // A stale cleanup selection must never remove a reference that has just
  // moved, even if the watcher has not yet delivered the filesystem event.
  func checkCleanup(_ session: Session) throws {
    let staged = session.stagedTree
    let paths = Self.paths(session.document)
    guard blocked.isEmpty, paths.allSatisfy({ path in
      if staged.files[path] != nil || staged.directories.contains(path) { return true }
      guard let url = try? BundleStore.safeURL(path, in: session.store.url),
        let state = MediaFileState(url) else { return false }
      return files[path].map { $0 == state.id } ?? true
    }) else {
      throw BundleFailure(NativeLanguage.current == "en"
        ? "Check missing or ambiguous attachment links before cleaning up."
        : "存在缺失或待核对的附件，请先检查正文链接，再批量清理。")
    }
  }

  // fsgetpath asks the mounted filesystem directly. No recursive directory
  // walk, attachment reads, or filename/size guesses, even for a missing file.
  func reconcile(_ session: Session, paths: Set<String>) -> Bool {
    let store = session.store
    guard store.warning == nil, !store.isMarkdownFile, !session.isUntitled,
      !paths.isEmpty || !files.isEmpty else { return false }
    let loading = root != store.url
    bind(store)
    if loading && paths.contains(where: { files[$0] == nil }) { recoverLegacyIDs(store, paths: paths) }
    let previousBlocked = blocked
    blocked.removeAll()
    guard !files.isEmpty else { return false }
    let staged = session.stagedTree
    let root = store.url
    let canonical = root.resolvingSymlinksInPath().standardizedFileURL
    let prefix = canonical.path + "/"
    var moves = [String: String]()
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    for path in paths {
      guard let expected = files[path], staged.files[path] == nil, !staged.directories.contains(path),
        expected.created > 0 else { continue }
      let result = fsgetpath(&buffer, buffer.count, &volume, expected.number)
      guard result > 0 else { continue }
      let resolved = String(cString: buffer)
      if resolved == prefix + path { continue }
      let destination = URL(fileURLWithPath: resolved, isDirectory: expected.directory).standardizedFileURL
      guard let target = WorkspaceFiles.relative(destination, to: canonical),
        target != path, target.hasPrefix("attachments/"),
        !target.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
        (try? DocumentAssets.relativePath(DocumentAssets.encodedPath(target))) == target,
        let safe = try? BundleStore.safeURL(target, in: root),
        let candidate = MediaFileState(safe), candidate.device == device, candidate.id == expected
      else { continue }
      // A hard link still present at the original path needs no repair.
      if let old = try? BundleStore.safeURL(path, in: root), let state = MediaFileState(old),
        state.id == expected && state.device == device && !candidate.unique { continue }
      guard candidate.unique, staged.files[target] == nil, !staged.directories.contains(target) else {
        blocked.insert(path)
        continue
      }
      moves[path] = target
    }
    // A and B may swap names. But if A moves onto a still-referenced
    // missing B, do not silently merge their two sets of references.
    var collisions = moves.values.filter { paths.contains($0) && moves[$0] == nil }
    if !collisions.isEmpty {
      let sources = Dictionary(grouping: moves.keys, by: { moves[$0]! })
      while let target = collisions.popLast() {
        blocked.insert(target)
        for source in sources[target] ?? [] where moves.removeValue(forKey: source) != nil {
          collisions.append(source)
        }
      }
    }
    if !moves.isEmpty {
      let original = files
      for source in moves.keys { files.removeValue(forKey: source) }
      for (source, target) in moves { files[target] = original[source] }
      session.document = AttachmentReferences.followingMoves(session.document, paths: moves)
      pendingSave = true
    }
    return !moves.isEmpty || previousBlocked != blocked
  }
}


extension AttachmentLocations {
  /// A workspace scan may seed a missing index, never replace an observation
  /// made by an editor. Opening a BundleStore here could recover or migrate a
  /// note, so use only the read-only snapshot reader used by the workspace.
  static func seedIndex(for url: URL, documentID: String, workspace: URL, legacy: URL?,
    request: SearchRequest) throws -> Bool {
    let fm = FileManager.default
    let index = AttachmentLocations()
    guard !request.cancelled, let relative = WorkspaceFiles.relative(url, to: workspace),
      let bundle = try? BundleStore.safeURL(relative, in: workspace),
      let original = MediaFileState(bundle), original.directory else { return false }
    let attachments = bundle.appendingPathComponent("attachments", isDirectory: true)
    guard MediaFileState(attachments)?.directory == true else { return false }
    index.prepareIndex(at: bundle, documentID: documentID)
    guard let destination = index.indexURL, !fm.fileExists(atPath: destination.path) else { return false }

    // New notes have an empty attachments directory. Avoid decoding their
    // rich documents again just to discover that they have no files.
    guard fm.enumerator(at: attachments, includingPropertiesForKeys: [],
      options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])?.nextObject() != nil else { return false }
    let journal = bundle.appendingPathComponent(".native-recovery")
    if fm.fileExists(atPath: journal.path) {
      guard MediaFileState(journal)?.directory == true,
        try fm.contentsOfDirectory(atPath: journal.path).isEmpty else { return false }
    }
    let manifest = try BundleStore.safeURL("manifest.json", in: bundle)
    let stamp = MediaFileState(manifest)
    let snapshot = try LegacyDatabase.readBundle(bundle, workspaceRoot: workspace, cacheDirectory: legacy)
    guard !request.cancelled, snapshot.manifest["documentId"].string == documentID,
      snapshot.manifest["formatVersion"].int <= 2 else { return false }
    let paths = Self.paths(snapshot.document)
    var observations = [String: AttachmentFileID]()
    for path in paths {
      if request.cancelled { return false }
      guard let file = try? BundleStore.safeURL(path, in: bundle),
        let state = MediaFileState(file), state.device == index.device, state.id.created > 0 else { continue }
      observations[path] = state.id
    }
    guard !observations.isEmpty, !request.cancelled else { return false }
    let parent = destination.deletingLastPathComponent()
    try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let staging = parent.appendingPathComponent("." + UUID().uuidString)
    defer { try? fm.removeItem(at: staging) }
    try PropertyListEncoder().encode(observations).write(to: staging, options: .withoutOverwriting)
    guard !request.cancelled, MediaFileState(bundle) == original, MediaFileState(manifest) == stamp else { return false }
    try WorkspaceFiles.moveExclusive(staging, to: destination)
    return true
  }
}
