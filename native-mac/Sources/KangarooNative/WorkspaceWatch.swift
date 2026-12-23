import CoreServices
import Darwin
import Foundation

/// Watches the workspace as a tree. Saves inside packages do not rebuild the navigator.
final class WorkspaceWatch {
  private let root: URL
  private let onChange: () -> Void
  private let isRelevant: ((String) -> Bool)?
  private var stream: FSEventStreamRef?
  private var pending: DispatchWorkItem?

  init(root: URL, isRelevant: ((String) -> Bool)? = nil, onChange: @escaping () -> Void) {
    if let resolved = realpath(root.path, nil) {
      self.root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
      free(resolved)
    } else {
      self.root = root
    }
    self.onChange = onChange
    self.isRelevant = isRelevant
    var context = FSEventStreamContext(version: 0,
      info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, _, rawPaths, _, _ in
      guard let info else { return }
      let watch = Unmanaged<WorkspaceWatch>.fromOpaque(info).takeUnretainedValue()
      let paths = unsafeBitCast(rawPaths, to: CFArray.self) as? [String] ?? []
      watch.changed(paths)
    }
    let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents
      | kFSEventStreamCreateFlagNoDefer
    stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [self.root.path] as CFArray,
      FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, FSEventStreamCreateFlags(flags))
    if let stream {
      FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
      if !FSEventStreamStart(stream) { stop() }
    }
  }
  deinit { stop() }

  func stop() {
    pending?.cancel()
    pending = nil
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
    self.stream = nil
  }

  private func changed(_ paths: [String]) {
    let relevant = paths.contains { path in
      let url = URL(fileURLWithPath: path)
      if url.path == root.path { return true }
      guard let relative = WorkspaceFiles.relative(url, to: root) else { return false }
      if let isRelevant { return isRelevant(relative) }
      let components = relative.split(separator: "/")
      if components.contains(where: { $0.hasPrefix(".") }) { return false }
      var ancestor = root
      for component in components.dropLast() {
        ancestor.appendPathComponent(String(component))
        if WorkspaceFiles.isBundle(ancestor) { return false }
      }
      return true
    }
    guard relevant else { return }
    pending?.cancel()
    let action = DispatchWorkItem { [weak self] in self?.onChange() }
    pending = action
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: action)
  }
}
