import AppKit

/// One pass per workspace activation. The initial todo scan already knows
/// which bundles exist, so there is no second directory traversal.
final class WorkspaceAttachmentBackfill {
  struct Candidate {
    let url: URL
    let documentID: String
  }
  private let queue = DispatchQueue(label: "Kangaroo.attachment-backfill", qos: .background)
  private var active: SearchRequest?
  var running: Bool { active != nil }
  private(set) var created = 0

  func stop() {
    active?.cancel()
    active = nil
    created = 0
  }

  func start(_ candidates: [Candidate], in root: URL, owner: NativeApp) {
    stop()
    guard !candidates.isEmpty else { return }
    let request = SearchRequest()
    active = request
    schedule(candidates, start: 0, in: root, owner: owner, request: request, delay: 4)
  }

  private func schedule(_ candidates: [Candidate], start: Int, in root: URL,
    owner: NativeApp, request: SearchRequest, delay: TimeInterval) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak owner] in
      guard let self, self.active === request else { return }
      guard let app = owner, app.workspace == root, !app.rendererClosed, !app.terminationApproved else {
        self.stop()
        return
      }
      if ProcessInfo.processInfo.systemUptime - app.window.lastInteraction < 1.5
        || app.window.inLiveResize || app.pendingComposition != nil || app.pointerGesture != nil
        || app.saveActionInProgress || !app.automaticSaveJobs.isEmpty || app.assetImportController != nil {
        self.schedule(candidates, start: start, in: root, owner: app, request: request, delay: 1)
        return
      }
      let legacy = app.legacyDatabaseCacheDirectory
      let current = app.current?.store.url.path
      self.queue.async { [weak self, weak app] in
        let deadline = DispatchTime.now() + .milliseconds(30)
        var next = start, count = 0
        repeat {
          if request.cancelled { return }
          let item = candidates[next]
          next += 1
          // The foreground editor already tracks the active document.
          if item.url.path != current, autoreleasepool(invoking: {
            (try? AttachmentLocations.seedIndex(for: item.url, documentID: item.documentID,
              workspace: root, legacy: legacy, request: request)) == true
          }) { count += 1 }
        } while next < candidates.count && next - start < 8 && DispatchTime.now() < deadline
        DispatchQueue.main.async { [weak self, weak app, next, count] in
          guard let self, let app, self.active === request else { return }
          self.created += count
          if next < candidates.count {
            self.schedule(candidates, start: next, in: root, owner: app, request: request, delay: 0.15)
          } else {
            self.active = nil
          }
        }
      }
    }
  }
}
