import AppKit
import KangarooCore

struct WorkspaceDragEntry: Codable {
  static let type = NSPasteboard.PasteboardType("com.wisdom.kangaroo.workspace-entry")
  let path: String
  let isDirectory: Bool
  let isBundle: Bool
  var copyIntent: Bool?

  init(_ entry: WorkspaceEntry, copyIntent: Bool? = nil) {
    path = entry.url.path
    isDirectory = entry.kind == .directory
    isBundle = entry.kind == .bundle
    self.copyIntent = copyIntent
  }
  static func load(_ board: NSPasteboard) -> WorkspaceDragEntry? {
    board.data(forType: type).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
  }
}

enum WorkspaceDrop {
  case reorder(source: URL, target: URL, after: Bool, copy: Bool)
  case place(source: URL, directory: URL, copy: Bool)
  case importBundles([URL], directory: URL)

  var operation: NSDragOperation {
    switch self {
    case .reorder(_, _, _, let copy), .place(_, _, let copy): return copy ? .copy : .move
    case .importBundles: return .copy
    }
  }
}

class WorkspaceRowButton: SidebarRowButton {
  override var acceptsFirstResponder: Bool { isEnabled }
  override func keyDown(with event: NSEvent) {
    guard let app = target as? NativeApp, window?.firstResponder === self,
      event.modifierFlags.intersection([.control, .command, .option]).isEmpty else {
      super.keyDown(with: event)
      return
    }
    let header = app.workspace == nil ? app.workspaceOpenButton : app.workspaceHeaderButtons.last
    switch event.keyCode {
    case 48:
      if event.modifierFlags.contains(.shift) { window?.makeFirstResponder(header) }
      else { window?.makeFirstResponder(app.editorInputTarget) }
    case 53: window?.makeFirstResponder(app.editorInputTarget)
    case 36, 76:
      if !event.isARepeat { performClick(nil) }
    case 125, 126, 115, 119:
      let rows = app.tree.arrangedSubviews.compactMap { $0 as? WorkspaceRowButton }
      guard let index = rows.firstIndex(of: self) else { return }
      let next = event.keyCode == 115 ? 0 : event.keyCode == 119 ? rows.count - 1
        : index + (event.keyCode == 125 ? 1 : -1)
      if next < 0 { window?.makeFirstResponder(header) }
      else if rows.indices.contains(next) { rows[next].focusRow() }
    case 123, 124:
      guard let row = self as? WorkspaceTreeButton, let entry = row.entry else { return }
      if entry.kind == .directory, row.isExpanded == (event.keyCode == 123) {
        performClick(nil)
      } else if event.keyCode == 123 {
        app.workspaceRow(entry.url.deletingLastPathComponent())?.focusRow()
      } else if row.isExpanded, let index = app.tree.arrangedSubviews.firstIndex(of: self),
        let child = app.tree.arrangedSubviews.dropFirst(index + 1).first as? WorkspaceTreeButton,
        child.rowIndent > rowIndent {
        child.focusRow()
      }
    default: super.keyDown(with: event)
    }
  }

  func focusRow() {
    guard window?.makeFirstResponder(self) == true else { return }
    if let row = self as? WorkspaceTreeButton, let entry = row.entry {
      row.owner?.selectedWorkspaceEntry = entry.url
      row.owner?.refreshWorkspaceSelection()
    }
    scrollToVisible(bounds)
  }
}

final class WorkspaceTreeButton: WorkspaceRowButton, NSDraggingSource {
  weak var owner: NativeApp?
  private(set) var entry: WorkspaceEntry?
  var isExpanded = false
  private var hoverStart: TimeInterval?
  private var drop: WorkspaceDrop?
  func configure(_ entry: WorkspaceEntry, owner: NativeApp) {
    self.entry = entry
    self.owner = owner
    identifier = .init(entry.url.path)
    toolTip = entry.url.path
    registerForDraggedTypes([WorkspaceDragEntry.type, .fileURL])
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let owner, let entry else { return nil }
    owner.selectedWorkspaceEntry = entry.url
    owner.refreshWorkspaceSelection()
    window?.makeFirstResponder(self)
    return owner.workspaceContextMenu(for: entry)
  }

  override func mouseDown(with event: NSEvent) {
    guard let window, let entry, let owner else { return }
    window.makeFirstResponder(self)
    let origin = event.locationInWindow
    while let next = window.nextLeftDragEvent() {
      let point = convert(next.locationInWindow, from: nil)
      if next.type == .leftMouseUp {
        if bounds.contains(point) { performClick(nil) }
        return
      }
      if hypot(next.locationInWindow.x - origin.x, next.locationInWindow.y - origin.y) < 4 { continue }
      guard let workspace = owner.workspace, owner.workspaceInlineRename == nil,
        ![WorkspaceFiles.diary, WorkspaceFiles.trash].contains(where: {
          workspace.appendingPathComponent($0).path == entry.url.path
        }) else { return }
      owner.selectedWorkspaceEntry = entry.url
      owner.refreshWorkspaceSelection()
      let value = WorkspaceDragEntry(entry, copyIntent: event.modifierFlags.contains(.option))
      let data = NSPasteboardItem()
      data.setData((try? JSONEncoder().encode(value)) ?? Data(), forType: WorkspaceDragEntry.type)
      if entry.kind != .bundle { data.setString(entry.url.absoluteString, forType: .fileURL) }
      let item = NSDraggingItem(pasteboardWriter: data)
      if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
        cacheDisplay(in: bounds, to: bitmap)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        item.setDraggingFrame(bounds, contents: image)
      }
      beginDraggingSession(with: [item], event: next, source: self)
      return
    }
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    if context == .withinApplication { return [.copy, .move] }
    return entry?.kind == .bundle ? [] : .copy
  }
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    hoverStart = nil
    return draggingUpdated(sender)
  }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let point = convert(sender.draggingLocation, from: nil)
    let fraction = (bounds.maxY - point.y) / max(1, bounds.height)
    let center = (0.28...0.72).contains(fraction)
    if center, hoverStart == nil { hoverStart = ProcessInfo.processInfo.systemUptime }
    if !center { hoverStart = nil }
    let elapsed = hoverStart.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
    drop = owner?.planWorkspaceDrop(sender.draggingPasteboard, onto: entry, fraction: fraction, linger: elapsed)
    needsDisplay = true
    return drop?.operation ?? []
  }
  override func wantsPeriodicDraggingUpdates() -> Bool { true }
  override func draggingExited(_ sender: (any NSDraggingInfo)?) { clearDrop() }
  override func draggingEnded(_ sender: any NSDraggingInfo) { clearDrop() }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !draggingUpdated(sender).isEmpty }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let action = drop
    clearDrop()
    return action.map { owner?.performWorkspaceDrop($0) ?? false } ?? false
  }
  private func clearDrop() { hoverStart = nil; drop = nil; needsDisplay = true }

  @objc func copy(_ sender: Any?) { owner?.copyWorkspaceSelection() }
  @objc func paste(_ sender: Any?) { owner?.pasteWorkspaceSelection() }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if entry?.kind == .directory {
      let image = NSImage(systemSymbolName: isExpanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 8, weight: .medium))
      image?.withSymbolConfiguration(.init(hierarchicalColor: contentTintColor ?? .labelColor))?
        .draw(in: NSRect(x: rowIndent - 10, y: bounds.midY - 4, width: 8, height: 8))
    }
    if let drop {
      let accent = NativeTheme.color("accent")
      switch drop {
      case .reorder(_, _, let after, _):
        accent.setFill()
        NSRect(x: 4, y: after ? 0 : bounds.height - 2, width: max(0, bounds.width - 8), height: 2).fill()
      default:
        accent.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).stroke()
      }
    }
  }
}

final class WorkspaceTreeScrollView: NSScrollView {
  weak var owner: NativeApp?
  private var drop: WorkspaceDrop?
  override var acceptsFirstResponder: Bool { true }
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let owner, let root = owner.workspace, let entry = WorkspaceFiles.entry(root) else { return nil }
    return owner.workspaceContextMenu(for: entry)
  }
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    owner?.selectedWorkspaceEntry = nil
    owner?.refreshWorkspaceSelection()
  }
  @objc func copy(_ sender: Any?) { owner?.copyWorkspaceSelection() }
  @objc func paste(_ sender: Any?) { owner?.pasteWorkspaceSelection() }
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    drop = owner?.planWorkspaceDrop(sender.draggingPasteboard, onto: nil)
    layer?.borderWidth = drop == nil ? 0 : 1
    layer?.borderColor = NativeTheme.color("accent").cgColor
    return drop?.operation ?? []
  }
  override func draggingExited(_ sender: (any NSDraggingInfo)?) { clearDrop() }
  override func draggingEnded(_ sender: any NSDraggingInfo) { clearDrop() }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !draggingUpdated(sender).isEmpty }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let action = drop
    clearDrop()
    return action.map { owner?.performWorkspaceDrop($0) ?? false } ?? false
  }
  private func clearDrop() { drop = nil; layer?.borderWidth = 0 }
}

extension NativeApp {
  func planWorkspaceDrop(_ board: NSPasteboard, onto entry: WorkspaceEntry?, fraction: CGFloat = 0.5,
    linger: TimeInterval = 0) -> WorkspaceDrop? {
    guard let workspace, workspaceInlineRename == nil,
      entry.map({ !isWorkspaceTrash($0.url) && !isWorkspaceDiary($0.url) }) ?? true else { return nil }
    let directory = entry.map { $0.kind == .directory ? $0.url : $0.url.deletingLastPathComponent() } ?? workspace
    if let drag = WorkspaceDragEntry.load(board) {
      let source = URL(fileURLWithPath: drag.path)
      guard WorkspaceFiles.contains(source, in: workspace), source.path != entry?.url.path,
        source.path != workspace.appendingPathComponent(WorkspaceFiles.diary).path,
        source.path != workspace.appendingPathComponent(WorkspaceFiles.trash).path else { return nil }
      let copy = drag.copyIntent == true
      guard copy || drag.isDirectory || drag.isBundle else { return nil }
      if let entry, !isWorkspaceTrash(source), !isWorkspaceDiary(source),
        source.deletingLastPathComponent().path == entry.url.deletingLastPathComponent().path,
        workspaceOrder.mode(entry.url.deletingLastPathComponent()) == .manual,
        entry.kind != .directory || !(0.28...0.72).contains(fraction) || linger < 0.28 {
        return .reorder(source: source, target: entry.url, after: fraction >= 0.5, copy: copy)
      }
      guard entry == nil || entry?.kind == .directory, !WorkspaceFiles.contains(directory, in: source),
        copy || source.deletingLastPathComponent().path != directory.path else { return nil }
      return .place(source: source, directory: directory, copy: copy)
    }
    let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    let bundles = urls.filter { WorkspaceFiles.entry($0)?.kind == .bundle }
    return bundles.isEmpty ? nil : .importBundles(bundles, directory: directory)
  }

  func performWorkspaceDrop(_ action: WorkspaceDrop) -> Bool {
    performAfterAutomaticSaves {
      do { try self.commitWorkspaceDrop(action) }
      catch { self.show(error) }
    }
  }

  func commitWorkspaceDrop(_ action: WorkspaceDrop) throws {
    switch action {
    case .reorder(let source, let target, let after, let copy):
      if copy { try copyWorkspaceEntry(source, into: target.deletingLastPathComponent(), anchor: target, after: after) }
      else { _ = reorderWorkspaceEntry(source, relativeTo: target, after: after) }
    case .place(let source, let directory, let copy):
      if copy { try copyWorkspaceEntry(source, into: directory) }
      else if let workspace, isWorkspaceTrash(source) {
        let folder = try workspaceDirectory(directory)
        if let item = workspaceTrashItem(at: source) {
          let restored = try TrashStore(root: workspace).restore(item, toFolder: folder)
          recordWorkspaceArrival(restored)
          revealWorkspaceEntry(restored)
        } else if let entry = WorkspaceFiles.entry(source), entry.kind != .file {
          let destination = folder.appendingPathComponent(source.lastPathComponent)
          _ = try WorkspaceFiles.checked(source, in: workspace)
          try WorkspaceFiles.moveExclusive(source, to: destination)
          recordWorkspaceArrival(destination)
          revealWorkspaceEntry(destination)
        }
      } else {
        _ = try relocateWorkspaceEntry(source, to: directory.appendingPathComponent(source.lastPathComponent))
      }
    case .importBundles(let bundles, let directory):
      try importWorkspaceBundles(bundles, into: directory)
    }
  }

  func copyWorkspaceSelection(to board: NSPasteboard = .editorClipboard) {
    guard let selectedWorkspaceEntry, let entry = WorkspaceFiles.entry(selectedWorkspaceEntry),
      let payload = try? JSONEncoder().encode(WorkspaceDragEntry(entry)) else { return }
    board.clearContents()
    board.setData(payload, forType: WorkspaceDragEntry.type)
    board.setString(entry.url.path, forType: .string)
  }

  func pasteWorkspaceSelection(from board: NSPasteboard = .editorClipboard) {
    guard let directory = workspaceCreationTarget(),
      let path = WorkspaceDragEntry.load(board)?.path ?? board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
      path.hasPrefix("/") else { return }
    do {
      try copyWorkspaceEntry(URL(fileURLWithPath: path), into: directory,
        anchor: selectedWorkspaceEntry)
    } catch { show(error) }
  }
}

final class WorkspaceHeaderView: NSView {
  weak var owner: NativeApp?
  lazy var preferredHeight = heightAnchor.constraint(equalToConstant: 30)
  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    guard let owner else { return }
    let buttons = owner.workspace == nil ? [owner.workspaceOpenButton].compactMap { $0 } : owner.workspaceHeaderButtons
    let width = bounds.width
    let columns = max(1, min(buttons.count, Int(max(0, width - 8) / 24)))
    let rows = (buttons.count + columns - 1) / columns
    let compact = width < CGFloat(buttons.count * 24) + 93
    let height: CGFloat = compact ? 28 + CGFloat(rows * 25) : 30
    if preferredHeight.constant != height { preferredHeight.constant = height }
    if !isHidden, owner.workspaceContentHeight?.constant != -height {
      owner.workspaceContentHeight?.constant = -height
    }
    let inset = min(8, max(0, (width - CGFloat(columns * 24)) / 2))
    let textWidth = compact ? width - 16 : width - CGFloat(buttons.count * 24) - 18
    owner.workspaceHeading.frame = NSRect(x: 8, y: compact ? 4 : 5, width: max(0, textWidth), height: 20)
    for (index, button) in buttons.enumerated() {
      let origin = compact ? inset : width - inset - CGFloat(columns * 24)
      button.frame = NSRect(x: origin + CGFloat((index % columns) * 24),
        y: compact ? 26 + CGFloat((index / columns) * 25) : 2.5, width: 24, height: 24)
    }
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    registerForDraggedTypes([WorkspaceDragEntry.type, .fileURL])
  }
  private var tree: WorkspaceTreeScrollView? { owner?.workspaceScroll as? WorkspaceTreeScrollView }
  override func menu(for event: NSEvent) -> NSMenu? { tree?.menu(for: event) }
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { tree?.draggingEntered(sender) ?? [] }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { tree?.draggingUpdated(sender) ?? [] }
  override func draggingExited(_ sender: (any NSDraggingInfo)?) { tree?.draggingExited(sender) }
  override func draggingEnded(_ sender: any NSDraggingInfo) { tree?.draggingEnded(sender) }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { tree?.prepareForDragOperation(sender) ?? false }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { tree?.performDragOperation(sender) ?? false }
}
