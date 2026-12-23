import Foundation
import KangarooCore

// Snapshot the file we actually rendered. A replacement may have the same name,
// byte count and modification date. The inode and change time disambiguate it.
struct MediaFileState: Equatable {
  let id: AttachmentFileID
  let device: dev_t
  let unique: Bool
  let identity: String
  let directory: Bool
  let size: Int64
  let changeSeconds: Int
  let changeNanoseconds: Int

  init?(_ url: URL) {
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_ino != 0 else { return nil }
    let type = info.st_mode & S_IFMT
    guard type == S_IFREG || type == S_IFDIR else { return nil }
    directory = type == S_IFDIR
    device = info.st_dev
    id = AttachmentFileID(info)
    unique = directory || info.st_nlink == 1
    identity = "\(info.st_dev):\(info.st_ino)"
    size = info.st_size
    changeSeconds = info.st_ctimespec.tv_sec
    changeNanoseconds = info.st_ctimespec.tv_nsec
  }
}

extension NativeApp {
  func attachmentIdentity(at url: URL) -> (String, Bool)? {
    guard let state = MediaFileState(url) else { return nil }
    return (state.identity, state.directory)
  }

  func scheduleAttachmentSave(_ session: Session) {
    guard current === session, session.dirty else { return }
    if saveActionInProgress {
      deferredAutomaticSaveSession = session
    } else {
      scheduleAutomaticSave(session)
    }
  }

  func refreshAttachmentsFromDisk(_ session: Session) {
    guard current === session, attachmentNameEditor == nil else { return }
    let paths = AttachmentLocations.paths(session.document)
    let changed = session.attachmentLocations.reconcile(session, paths: paths)
    if !changed { session.attachmentLocations.observe(session, paths: paths, rendered: []) }
    // A watcher callback runs inside performAfterAutomaticSaves. Restore the
    // timer it cancelled, including when a second event has no more work.
    defer { scheduleAttachmentSave(session) }
    // The sidebar may never have been opened. Check the rendered cards themselves.
    let staged = session.stagedTree
    if changed || mediaViews.contains(where: { card in
      guard let path = card.attachmentPath, !card.isRemote else { return false }
      if staged.files[path] != nil || staged.directories.contains(path) { return false }
      return !card.matchesFile(in: session.store.resourceRoot)
    }) {
      renderKeepingViewport(selection: selection())
    } else {
      rebuildAttachmentSidebar()
    }
  }
}
