import AVKit
import AppKit
import KangarooCore
import UniformTypeIdentifiers

final class MediaResizeHandle: NSView {
  var roundPDFHandle = false
  var begin: (() -> Void)?
  var drag: ((CGFloat) -> Void)?
  var end: (() -> Void)?
  private var startX: CGFloat = 0
  private static let diagonalCursor: NSCursor = {
    if #available(macOS 15.0, *) { return NSCursor.frameResize(position: .bottomRight, directions: .all) }
    guard let image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil) else {
      return .crosshair
    }
    return NSCursor(image: image, hotSpot: NSPoint(x: image.size.width / 2, y: image.size.height / 2))
  }()
  override func resetCursorRects() {
    addCursorRect(bounds, cursor: roundPDFHandle ? Self.diagonalCursor : .resizeLeftRight)
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    if roundPDFHandle && !NSBezierPath(ovalIn: bounds).contains(convert(point, from: superview)) { return nil }
    return hit
  }
  override func mouseDown(with event: NSEvent) {
    startX = event.locationInWindow.x
    begin?()
  }
  override func mouseDragged(with event: NSEvent) { drag?(event.locationInWindow.x - startX) }
  override func mouseUp(with event: NSEvent) { end?() }
  override func draw(_ dirtyRect: NSRect) {
    if roundPDFHandle {
      let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
      PDFCardLayout.mix(NativeTheme.color("accent"), .white, fraction: 0.18).setFill()
      circle.fill()
      NSColor.white.withAlphaComponent(0.92).setStroke()
      circle.lineWidth = 2
      circle.stroke()
      return
    }
    NSColor.secondaryLabelColor.setStroke()
    let path = NSBezierPath()
    path.lineWidth = 1.5
    path.move(to: NSPoint(x: 5, y: 3))
    path.line(to: NSPoint(x: 15, y: 13))
    path.move(to: NSPoint(x: 10, y: 3))
    path.line(to: NSPoint(x: 15, y: 8))
    path.stroke()
  }
}

// A playing video belongs to its tab, even when the editor leaves the two-tab cache.
// Keep only the player and its source identity, never the view or document tree.
final class BackgroundVideo {
  let player: AVPlayer
  let url: URL
  let fileState: MediaFileState
  let nodeID: String
  private var observers = [NSObjectProtocol]()

  init?(card: NativeMediaCard, session: Session) {
    guard let url = card.url, let fileState = card.fileState, let player = card.playerView?.player,
      let item = player.currentItem, player.rate != 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
    else { return nil }
    self.url = url
    self.fileState = fileState
    self.player = player
    nodeID = card.node["attrs"]["id"].string
    let path = card.path
    for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) {
        [weak self, weak session] _ in
        guard let self, let session, session.backgroundVideos[path] === self else { return }
        session.backgroundVideos.removeValue(forKey: path)
      })
    }
  }

  deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
}

extension Session {
  func reconnectVideos(in cards: [NativeMediaCard]) {
    guard !backgroundVideos.isEmpty else { return }
    for card in cards where card.kind == "video" {
      if let video = backgroundVideos.removeValue(forKey: card.path) { card.reconnectVideo(video) }
    }
    // Stop unclaimed players if their cards disappeared while this tab was hidden.
    stopBackgroundVideos()
  }

  func stopBackgroundVideos() {
    for video in backgroundVideos.values { video.player.pause() }
    backgroundVideos.removeAll()
  }
}

final class NativeMediaCard: NSView, NSMenuItemValidation, NSDraggingSource {
  static let moveType = NSPasteboard.PasteboardType("app.kangaroo.editor.media-move")
  let moveToken = UUID().uuidString
  var onDragEnd: (() -> Void)?
  private var dragOrigin: NSPoint?
  private(set) var path: [Int]
  func shiftTopLevelIndex(by delta: Int) { path[0] += delta }

  let node: JSONValue
  private(set) var url: URL?
  private(set) var fileState: MediaFileState?
  let attachmentPath: String?
  private(set) var contentsDeferred = false
  private var parked = false

  // Saving a staged file changes its URL and inode, but the preview already
  // shows the exact bytes accepted by BundleStore. Keep its decoder alive.
  func adoptCommittedFile(_ session: Session, saved: AssetTree) {
    guard let path = attachmentPath, let url, let fileState,
      url.path == session.previewDirectory.appendingPathComponent(path).path,
      saved.files[path].map({ $0 == session.stagedAssets[path] }) == true
        || (saved.directories.contains(path) && session.stagedDirectories.contains(path)),
      let file = try? BundleStore.safeURL(path, in: session.store.resourceRoot),
      let state = MediaFileState(file), state.directory == fileState.directory,
      state.directory || state.size == fileState.size else { return }
    self.url = file
    self.fileState = state
  }

  func matchesFile(in root: URL) -> Bool {
    guard let attachmentPath else { return false }
    let resolved = try? BundleStore.safeURL(attachmentPath, in: root)
    return resolved == url && resolved.flatMap(MediaFileState.init) == fileState
  }

  let editable: Bool
  private(set) lazy var imageView = NSImageView()
  private var fileTitle = ""
  private(set) lazy var titleLabel = NSTextField(labelWithString: fileTitle)
  private(set) lazy var detailLabel = NSTextField(labelWithString: "")
  private var pdfIcon: NSTextField?
  private(set) var pdfSelectionRing: PDFSelectionRing?
  private(set) lazy var messageLabel = NSTextField(wrappingLabelWithString: "")
  private(set) lazy var openButton = BorderlessButton(title: NativeLanguage.text("打开 ↗"), target: nil, action: nil)
  private(set) lazy var iconView = NSImageView()
  private(set) lazy var resizeHandle = MediaResizeHandle()
  private let ruleLine = NSView()
  private var mathScroll: NSScrollView?
  private let gapCaret = NSView()
  var gapAfter: Bool? {
    didSet {
      if gapAfter != nil {
        gapCaret.wantsLayer = true
        gapCaret.layer?.backgroundColor = NativeTheme.color("accent").cgColor
        addSubview(gapCaret, positioned: .above, relativeTo: nil)
      } else { gapCaret.removeFromSuperview() }
      needsLayout = true
    }
  }
  var onGapKey: ((NSEvent) -> Bool)?
  var playerView: AVPlayerView?
  private var playerObservation: NSKeyValueObservation?
  private(set) var previewDeferred = false
  var isRemote = false
  var needsRemoteImage: Bool { isRemote && isImage && url == nil && !openButton.isEnabled }
  var needsViewportUpdate: Bool { contentsDeferred || needsRemoteImage }
  var remoteDownload: RemoteMedia?
  var thumbnailOperation: Operation?
  var selected = false { didSet { if selected != oldValue { updateAppearance() } } }
  var rangeSelected = false { didSet { if rangeSelected != oldValue { updateAppearance() } } }
  var canRename = false
  var onRename: (() -> Void)?
  var onSelect: (() -> Void)?
  var onOpen: (() -> Void)?
  var onSystemOpen: (() -> Void)?
  weak var owner: NativeApp?
  var onRevealFile: (() -> Void)?
  var onEditAttachmentLink: (() -> Void)?
  var onCopy: ((Bool) -> Void)?
  var onPaste: (() -> Void)?
  var onDelete: (() -> Void)?
  var onNewline: (() -> Void)?
  var onMove: ((NSEvent) -> Void)?
  var onTab: ((Bool) -> Bool)?
  var onSelectAll: (() -> Void)?
  var onResize: ((Int) -> Void)?
  var onTyping: ((NSEvent) -> Void)?
  var aspect: CGFloat = 1.4142
  var thumbnailLoaded = false
  var requestedWidth: CGFloat
  private var sizingWidth: CGFloat = 0
  private var widthRule: NSLayoutConstraint!
  private var heightRule: NSLayoutConstraint!
  let kind: String
  var isImage: Bool { kind == "image" }
  var hasPreview: Bool { ["image", "pdf", "video", "audio"].contains(kind) }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  init(node: JSONValue, path: [Int], url: URL?, editable: Bool, deferPreview: Bool = false, deferContents: Bool = false) {
    self.node = node
    self.path = path
    self.url = url
    self.editable = editable
    let type = url.flatMap { UTType(filenameExtension: $0.pathExtension) }
    let reference = node["attrs"][node.type == "image" ? "src" : "href"].string
    attachmentPath = try? DocumentAssets.relativePath(reference)
    fileState = url.flatMap(MediaFileState.init)
    let directory = fileState?.directory
      ?? (url.map { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true } ?? false)
    kind =
      node.type == "horizontalRule"
      ? "rule"
      : node.type == "kangarooBlockMath" ? "math" : directory
        ? "folder"
        : node.type == "image"
          ? "image"
          : node.type == "kangarooPdf"
            ? "pdf"
            : node.type == "kangarooVideo" || type?.conforms(to: .movie) == true
              ? "video" : type?.conforms(to: .audio) == true ? "audio" : "file"
    requestedWidth = node["attrs"]["width"].int > 0 ? CGFloat(node["attrs"]["width"].int) : 560
    if kind == "pdf" { requestedWidth = max(260, min(1600, requestedWidth)) }
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    wantsLayer = true
    layer?.cornerRadius = 12
    layer?.borderWidth = 1
    layer?.masksToBounds = true
    widthRule = widthAnchor.constraint(equalToConstant: requestedWidth)
    widthRule.priority = .defaultHigh
    heightRule = heightAnchor.constraint(equalToConstant: 88)
    NSLayoutConstraint.activate([widthRule, heightRule])
    if kind == "rule" {
      ruleLine.wantsLayer = true
      addSubview(ruleLine)
      heightRule.constant = 20
      layer?.cornerRadius = 0
      setAccessibilityLabel(NativeLanguage.text("分隔线"))
      setAccessibilityRole(.group)
      updateAppearance()
      return
    }
    if kind == "math" {
      let latex = node["attrs"]["latex"].string
      let result = MathRendering.render(latex, size: 22, block: true)
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.automaticallyAdjustsContentInsets = false
      scroll.contentInsets = NSEdgeInsets(top: 6, left: 10, bottom: 5, right: 10)
      scroll.hasHorizontalScroller = true
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.scrollerStyle = .overlay
      imageView.image = result.image
      imageView.frame.size = result.image.size
      scroll.documentView = imageView
      mathScroll = scroll
      addSubview(scroll)
      heightRule.constant = min(500, max(44, result.image.size.height + 16))
      layer?.cornerRadius = 8
      toolTip = result.error ?? "双击编辑公式"
      setAccessibilityLabel("公式：" + latex)
      setAccessibilityRole(.group)
      updateAppearance()
      return
    }
    let label = node["attrs"][isImage ? "alt" : "label"].string
    let basename = (reference as NSString).lastPathComponent
    let filename = basename.removingPercentEncoding ?? basename
    fileTitle = isImage && !label.isEmpty ? label : filename.isEmpty ? label : filename
    setAccessibilityLabel(fileTitle)
    setAccessibilityRole(.group)
    if !hasPreview {
      // A file row has a fixed height. Keep a real focus/drag target in the
      // stack, but avoid constructing its controls until it can be seen.
      heightRule.constant = 68
      if deferContents, attachmentPath != nil {
        contentsDeferred = true
        updateAppearance()
        return
      }
    }
    installContents(type: type, deferPreview: deferPreview)
  }

  func prepareFileControls() {
    guard contentsDeferred else { return }
    contentsDeferred = false
    installContents(type: url.flatMap { UTType(filenameExtension: $0.pathExtension) }, deferPreview: true)
    layoutFileControls(width: bounds.width)
  }

  private func installContents(type: UTType?, deferPreview: Bool) {
    for view in [titleLabel, detailLabel, openButton] as [NSView] { addSubview(view) }
    if hasPreview {
      for view in [imageView, messageLabel, resizeHandle] as [NSView] { addSubview(view) }
    } else { addSubview(iconView) }
    titleLabel.textColor = NativeTheme.color("text")
    detailLabel.textColor = NativeTheme.color("text-soft")
    titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
    titleLabel.lineBreakMode = .byTruncatingMiddle
    detailLabel.font = .systemFont(ofSize: 12)
    detailLabel.identifier = .init("theme-muted")
    detailLabel.lineBreakMode = .byTruncatingTail
    openButton.target = self
    openButton.action = #selector(openSystem)
    openButton.isBordered = false
    openButton.contentTintColor = NativeTheme.color("text-soft")
    let available = fileState != nil || (url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
    if kind == "pdf" { aspect = 1 / 1.4142 }
    openButton.isEnabled = available
    let size = fileState?.size ?? url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.map(Int64.init)
    let badge =
      kind == "folder"
      ? "文件夹"
      : kind == "pdf"
        ? "PDF 文档"
        : kind == "video" ? "视频" : kind == "audio" ? "音频" : type?.localizedDescription ?? "文件"
    let detail =
      available
      ? (kind == "folder"
        ? nil : size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) })
      : "文件已移动或丢失"
    detailLabel.stringValue = [badge, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(
      separator: " · ")
    if !hasPreview {
      iconView.image = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
        ?? NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
      updateAppearance()
      return
    }
    messageLabel.font = .systemFont(ofSize: 13)
    messageLabel.identifier = .init("theme-muted")
    messageLabel.alignment = .center
    imageView.imageScaling = .scaleProportionallyUpOrDown
    imageView.animates = isImage
    if !available {
      messageLabel.toolTip = NativeLanguage.text("文件已移动或丢失")
      messageLabel.stringValue = kind == "pdf" ? titleLabel.stringValue : "文件已移动或丢失"
    } else {
      if ["video", "audio"].contains(kind) { aspect = 16 / 9 }
      previewDeferred = true
      if !deferPreview { loadPreviewIfNeeded() }
    }
    resizeHandle.isHidden = !editable || !["image", "pdf", "video"].contains(kind)
    resizeHandle.begin = { [weak self] in
      guard let self else { return }
      self.onSelect?()
      self.sizingWidth = self.kind == "pdf" ? self.requestedWidth : self.bounds.width
    }
    resizeHandle.drag = { [weak self] delta in
      guard let self else { return }
      if self.kind == "pdf" {
        self.setWidth(max(260, min(1600, (self.sizingWidth + delta).rounded())))
        self.superview?.layoutSubtreeIfNeeded()
        return
      }
      let limit = max(
        1,
        self.superview.map {
          ($0 as? NSStackView).map { $0.bounds.width - $0.edgeInsets.left - $0.edgeInsets.right }
            ?? $0.bounds.width
        } ?? 1600)
      self.setWidth(
        min(
          limit,
          max(self.isImage ? 80 : 260, min(self.isImage ? limit : 1600, self.sizingWidth + delta))))
      self.superview?.layoutSubtreeIfNeeded()
    }
    resizeHandle.end = { [weak self] in
      guard let self else { return }
      self.onResize?(Int((self.kind == "pdf" ? self.requestedWidth : self.bounds.width).rounded()))
    }
    if kind == "pdf" {
      let icon = NSTextField(labelWithString: "📕")
      icon.font = .systemFont(ofSize: 16)
      addSubview(icon)
      pdfIcon = icon
      titleLabel.font = NSFont(name: "Menlo-Bold", size: 16)
      messageLabel.font = NSFont(name: "Menlo-Bold", size: 14.72)
      detailLabel.stringValue = "PDF"
      detailLabel.font = NSFont(name: "Menlo-Bold", size: 11.52)
      detailLabel.alignment = .center
      detailLabel.identifier = nil
      resizeHandle.roundPDFHandle = true
      pdfSelectionRing = PDFSelectionRing()
      layer?.masksToBounds = false
    }
    updateAppearance()
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  deinit {
    remoteDownload?.cancel()
    thumbnailOperation?.cancel()
    playerView?.player?.pause()
  }
  func showRemoteImage(_ file: URL, image: NSImage) {
    url = file
    fileState = MediaFileState(file)
    messageLabel.stringValue = ""
    messageLabel.toolTip = nil
    openButton.isHidden = true
    openButton.isEnabled = true
    resizeHandle.isHidden = !editable
    displayImage(image)
  }

  private func displayImage(_ image: NSImage) {
    imageView.image = image
    imageView.isHidden = false
    aspect = image.size.width / max(1, image.size.height)
    if node["attrs"]["width"].int <= 0 { setWidth(min(560, image.size.width)) }
    thumbnailLoaded = true
    needsLayout = true
    owner?.layoutPreviewAboveCaret(self)
  }

  // In long notes the stack contains views far outside the viewport. Delay
  // decoding and AVPlayer creation until a card is drawn or selected.
  func loadPreviewIfNeeded(player: AVPlayer? = nil) {
    prepareFileControls()
    guard previewDeferred, !parked else { return }
    previewDeferred = false
    if isImage, let url, let image = NSImage(contentsOf: url) {
      displayImage(image)
    } else if kind == "pdf", let url {
      aspect = 1 / 1.4142
      messageLabel.stringValue = titleLabel.stringValue
      thumbnailOperation = MediaThumbnails.pdf(url, width: requestedWidth) { [weak self] result in
        guard let self else { return }
        self.imageView.image = result.image
        self.aspect = result.aspect
        self.messageLabel.toolTip = result.message
        self.messageLabel.stringValue = result.image == nil ? self.titleLabel.stringValue : ""
        self.thumbnailLoaded = true
        self.needsLayout = true
        self.needsDisplay = true
        self.owner?.layoutPreviewAboveCaret(self)
      }
    } else if ["video", "audio"].contains(kind), let url {
      aspect = 16 / 9
      let view = AVPlayerView()
      view.player = player ?? AVPlayer(url: url)
      view.controlsStyle = .inline
      view.showsFullScreenToggleButton = kind == "video"
      view.showsSharingServiceButton = false
      addSubview(view, positioned: .below, relativeTo: resizeHandle)
      playerView = view
      playerObservation = view.player?.currentItem?.observe(\.status, options: [.initial, .new]) {
        [weak self] item, _ in
        guard item.status == .failed else { return }
        DispatchQueue.main.async { [weak self, weak item] in
          guard let item, self?.playerView?.player?.currentItem === item else { return }
          self?.playerView?.isHidden = true
          self?.messageLabel.stringValue = NativeLanguage.text("无法播放此文件，可尝试在系统应用中打开")
          self?.needsLayout = true
        }
      }
    } else if isImage {
      messageLabel.stringValue = NativeLanguage.text("无法解码图片，双击尝试系统预览")
    }
    needsLayout = true
  }

  override func viewWillDraw() {
    super.viewWillDraw()
    guard !parked, (contentsDeferred || previewDeferred), !visibleRect.isEmpty else { return }
    prepareFileControls()
    guard previewDeferred else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window != nil, !self.visibleRect.isEmpty else { return }
      self.loadPreviewIfNeeded()
    }
  }
  func detachPlayingVideo(into session: Session) {
    guard let video = BackgroundVideo(card: self, session: session) else { return }
    session.backgroundVideos[path] = video
    playerObservation = nil
    playerView?.player = nil
  }

  func reconnectVideo(_ video: BackgroundVideo) {
    guard kind == "video", previewDeferred, url == video.url, fileState == video.fileState,
      node["attrs"]["id"].string == video.nodeID else {
      video.player.pause()
      return
    }
    loadPreviewIfNeeded(player: video.player)
  }

  func park() {
    parked = true
    dragOrigin = nil
    if kind == "pdf" {
      pdfSelectionRing?.removeFromSuperview()
      resizeHandle.removeFromSuperview()
    }
    if let playerView {
      playerObservation = nil
      playerView.player?.pause()
      playerView.removeFromSuperview()
      self.playerView = nil
      messageLabel.stringValue = ""
      previewDeferred = true
    }
  }
  func resume() {
    parked = false
    if kind == "pdf" { needsLayout = true }
    if previewDeferred { needsDisplay = true }
  }
  func stop() {
    previewDeferred = false
    pdfSelectionRing?.removeFromSuperview()
    if kind == "pdf" { resizeHandle.removeFromSuperview() }
    playerView?.player?.pause()
    remoteDownload?.cancel()
    thumbnailOperation?.cancel()
  }
  func setWidth(_ width: CGFloat) {
    requestedWidth = max(1, width)
    widthRule.constant = requestedWidth
    needsLayout = true
  }
  func updateAppearance() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if kind == "pdf" {
      layer?.borderWidth = 0
      layer?.backgroundColor = NSColor.clear.cgColor
      titleLabel.textColor = NativeTheme.color("text")
      detailLabel.textColor = PDFCardLayout.mix(NativeTheme.color("accent-warm"), NativeTheme.color("text"), fraction: 0.12)
      messageLabel.textColor = PDFCardLayout.mix(NativeTheme.color("text"), NativeTheme.color("muted"), fraction: 0.28)
      let highlighted = selected || rangeSelected
      pdfSelectionRing?.isHidden = !highlighted
      pdfSelectionRing?.needsDisplay = true
      resizeHandle.isHidden = !editable || !highlighted
      resizeHandle.needsDisplay = true
      needsDisplay = true
      return
    }
    if kind == "rule" {
      ruleLine.layer?.backgroundColor = NativeTheme.editorDivider.cgColor
      layer?.borderColor = NativeTheme.color("accent").cgColor
      layer?.borderWidth = selected ? 2 : 0
      layer?.backgroundColor =
        (rangeSelected ? NativeTheme.color("accent").withAlphaComponent(0.12) : .clear).cgColor
      return
    }
    layer?.borderColor =
      (selected || rangeSelected
      ? NativeTheme.color("accent") : NativeTheme.color("native-media-border")).cgColor
    layer?.borderWidth = selected || rangeSelected ? 2 : 1
    layer?.backgroundColor =
      (rangeSelected
      ? NativeTheme.color("accent").withAlphaComponent(0.12)
      : NativeTheme.color(kind == "math" ? "native-code-bg" : "native-media-bg")).cgColor
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
  }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard kind == "pdf" else { return }
    let geometry = PDFCardLayout(width: bounds.width, aspect: aspect)
    let shell = NSBezierPath(roundedRect: geometry.shell.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
    let panel = NativeTheme.color("panel-soft")
    panel.withAlphaComponent(panel.alphaComponent * 0.82).setFill()
    shell.fill()
    NSGraphicsContext.saveGraphicsState()
    shell.addClip()
    panel.withAlphaComponent(panel.alphaComponent * 0.90).setFill()
    geometry.header.fill()
    let page = NativeTheme.color("preview-inline-code-bg")
    page.withAlphaComponent(page.alphaComponent * 0.92).setFill()
    geometry.preview.fill()
    if imageView.image == nil {
      let placeholder = NSBezierPath(roundedRect: geometry.preview.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
      PDFCardLayout.mix(.white, panel, fraction: 0.24).setFill()
      placeholder.fill()
      let border = NativeTheme.color("button-border")
      border.withAlphaComponent(border.alphaComponent * 0.65).setStroke()
      placeholder.setLineDash([3, 3], count: 2, phase: 0)
      placeholder.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    NativeTheme.color("accent-warm").withAlphaComponent(0.22).setStroke()
    shell.stroke()
    let border = NativeTheme.color("button-border")
    border.withAlphaComponent(border.alphaComponent * 0.58).setFill()
    NSRect(x: geometry.header.minX, y: geometry.header.maxY - 1, width: geometry.header.width, height: 1).fill()
    NativeTheme.color("accent-warm").withAlphaComponent(0.16).setFill()
    NSBezierPath(roundedRect: geometry.badge, xRadius: 9, yRadius: 9).fill()
  }

  override func layout() {
    super.layout()
    gapCaret.frame = NSRect(x: 10, y: gapAfter == true ? bounds.maxY - 3 : 1, width: 18, height: 2)
    if let mathScroll {
      mathScroll.frame = bounds
      return
    }
    let width = max(1, bounds.width)
    if kind == "rule" {
      ruleLine.frame = NSRect(x: 0, y: bounds.midY, width: width, height: 1)
      return
    }
    if !hasPreview {
      if !contentsDeferred { layoutFileControls(width: width) }
      return
    }
    if kind == "pdf" {
      let geometry = PDFCardLayout(width: width, aspect: aspect)
      if abs(heightRule.constant - geometry.shell.height) > 0.01 { heightRule.constant = geometry.shell.height }
      pdfIcon?.frame = geometry.icon
      titleLabel.frame = geometry.title
      detailLabel.frame = geometry.badge
      imageView.frame = geometry.preview
      imageView.wantsLayer = true
      imageView.layer?.cornerRadius = 12
      imageView.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
      imageView.layer?.masksToBounds = true
      // The canvas keeps the outline clear of the card's clip and allows a drag
      // to start on the outer half of the handle. Keep the handle above the ring.
      if !parked, let canvas = enclosingScrollView?.documentView as? EditorCanvasView, let ring = pdfSelectionRing {
        if resizeHandle.superview !== canvas {
          canvas.addSubview(ring, positioned: .above, relativeTo: nil)
          ring.translatesAutoresizingMaskIntoConstraints = false
          canvas.addSubview(resizeHandle, positioned: .above, relativeTo: nil)
          resizeHandle.translatesAutoresizingMaskIntoConstraints = false
          NSLayoutConstraint.activate([
            ring.leadingAnchor.constraint(equalTo: leadingAnchor),
            ring.trailingAnchor.constraint(equalTo: trailingAnchor),
            ring.topAnchor.constraint(equalTo: topAnchor, constant: -PDFSelectionRing.outset),
            ring.bottomAnchor.constraint(equalTo: bottomAnchor, constant: PDFSelectionRing.outset),
            resizeHandle.widthAnchor.constraint(equalToConstant: 16),
            resizeHandle.heightAnchor.constraint(equalToConstant: 16),
            resizeHandle.leadingAnchor.constraint(equalTo: trailingAnchor, constant: -(width - geometry.handle.minX)),
            resizeHandle.topAnchor.constraint(equalTo: bottomAnchor, constant: -7),
          ])
        }
      } else { resizeHandle.frame = geometry.handle }
      openButton.isHidden = true
      let labelHeight = max(19, messageLabel.intrinsicContentSize.height)
      messageLabel.frame = NSRect(x: geometry.preview.minX, y: geometry.preview.midY - labelHeight / 2,
        width: geometry.preview.width, height: labelHeight)
      messageLabel.isHidden = messageLabel.stringValue.isEmpty
      return
    }
    if isImage && isRemote && url == nil {
      // Loading needs only a status line. Reserve a retry button on failure.
      let compact = width < 250 && openButton.isEnabled
      let height: CGFloat = compact ? 94 : 68
      if heightRule.constant != height { heightRule.constant = height }
      imageView.isHidden = true
      resizeHandle.isHidden = true
      titleLabel.isHidden = false
      detailLabel.isHidden = true
      messageLabel.isHidden = false
      openButton.isHidden = !openButton.isEnabled
      let labelWidth = max(1, width - (compact || openButton.isHidden ? 20 : 130))
      titleLabel.frame = NSRect(x: 10, y: 10, width: labelWidth, height: 20)
      messageLabel.frame = NSRect(x: 10, y: 33, width: labelWidth, height: 18)
      openButton.frame = NSRect(x: compact ? 4 : width - 112, y: compact ? 56 : 18,
        width: min(104, max(1, width - 8)), height: 30)
      return
    }
    let contentHeight: CGFloat =
      isImage
      ? width / max(0.1, aspect)
      : kind == "video" ? max(180, min(280, width / max(0.1, aspect))) : kind == "audio" ? 72 : 0
    let height: CGFloat = contentHeight + (isImage ? 0 : 68)
    if abs(heightRule.constant - height) > 0.5 { heightRule.constant = height }
    imageView.isHidden = !["image", "pdf"].contains(kind)
    titleLabel.isHidden = isImage
    detailLabel.isHidden = isImage
    openButton.isHidden = isImage || width < 156
    titleLabel.frame = NSRect(x: 14, y: 9, width: max(1, width - 28), height: 22)
    imageView.frame = NSRect(x: 0, y: isImage ? 0 : 38, width: width, height: contentHeight)
    playerView?.frame = NSRect(x: 0, y: 38, width: width, height: contentHeight)
    detailLabel.frame = NSRect(x: 14, y: height - 24, width: max(1, width - 110), height: 18)
    openButton.frame = NSRect(x: max(0, width - 86), y: height - 28, width: 70, height: 24)
    messageLabel.frame = NSRect(
      x: 18, y: max(40, height / 2 - 20), width: max(1, width - 36), height: 50)
    messageLabel.isHidden = messageLabel.stringValue.isEmpty
    resizeHandle.frame = NSRect(x: width - 20, y: height - 20, width: 20, height: 20)
  }
  private func layoutFileControls(width: CGFloat) {
    openButton.isHidden = width < 156
    iconView.frame = NSRect(x: 14, y: 17, width: 34, height: 34)
    let labelWidth = max(1, width - (openButton.isHidden ? 70 : 132))
    titleLabel.frame = NSRect(x: 58, y: 13, width: labelWidth, height: 21)
    detailLabel.frame = NSRect(x: 58, y: 38, width: labelWidth, height: 17)
    openButton.frame = NSRect(x: max(0, width - 69), y: 20, width: 57, height: 28)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    if contentsDeferred && frame.contains(point) { prepareFileControls() }
    guard let hit = super.hitTest(point) else { return nil }
    // AppKit installs a field editor inside the rename control. Selecting the
    // card here would end editing before the user could position the caret.
    if let field = owner?.attachmentNameEditor?.field, hit === field || hit.isDescendant(of: field) {
      return hit
    }
    if kind == "math", hit is NSScroller { return hit }
    if (hasPreview && hit === resizeHandle) || hit === openButton || hit.isDescendant(of: openButton) { return hit }
    if let playerView, hit === playerView || hit.isDescendant(of: playerView) { return hit }
    return self
  }
  override func mouseDown(with event: NSEvent) {
    onSelect?()
    dragOrigin = event.clickCount == 1 && MediaEditing.types.contains(node.type)
      ? event.locationInWindow : nil
    if event.clickCount == 2 { onOpen?() }
  }
  override func mouseUp(with event: NSEvent) { dragOrigin = nil }
  func dragPasteboardItem() -> NSPasteboardItem? {
    let data = NSPasteboardItem()
    // A save can commit a staged file without rebuilding its card.
    let file: URL?
    if let attachmentPath, let owner, let session = owner.current {
      file = try? owner.existingAttachment(attachmentPath, session: session)
    } else {
      file = url
    }
    if let file, file.isFileURL, FileManager.default.isReadableFile(atPath: file.path) {
      data.setDraggedAttachment(file, image: isImage)
    }
    if editable { data.setString(moveToken, forType: Self.moveType) }
    return data.types.isEmpty ? nil : data
  }
  override func mouseDragged(with event: NSEvent) {
    guard let start = dragOrigin, window != nil,
      hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4 else { return }
    dragOrigin = nil
    guard let data = dragPasteboardItem() else { return }
    let item = NSDraggingItem(pasteboardWriter: data)
    let symbol = ["image": "photo", "video": "film", "pdf": "doc.richtext"][kind] ?? "paperclip"
    let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
    let pointer = convert(event.locationInWindow, from: nil)
    item.setDraggingFrame(NSRect(x: pointer.x - 16, y: pointer.y - 16, width: 32, height: 32), contents: icon)
    _ = beginDraggingSession(with: [item], event: event, source: self)
  }
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
    -> NSDragOperation {
    if context == .withinApplication { return editable ? .move : [] }
    return session.draggingPasteboard.availableType(from: [.fileURL]) != nil ? .copy : []
  }
  func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
    onDragEnd?()
  }
  override func scrollWheel(with event: NSEvent) {
    if let mathScroll,
      abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || imageView.bounds.height > mathScroll.contentSize.height {
      mathScroll.scrollWheel(with: event)
    } else { super.scrollWheel(with: event) }
  }
  var onDocumentNavigation: ((DocumentNavigation) -> Bool)?
  override func keyDown(with event: NSEvent) {
    if onGapKey?(event) == true { return }
    if let action = DocumentNavigation.key(event), onDocumentNavigation?(action) == true { return }
    if event.keyCode == 48, onTab?(event.modifierFlags.contains(.shift)) == true { return }
    if kind == "math", event.keyCode == 49, editable,
      event.modifierFlags.intersection([.command, .control]).isEmpty {
      onTyping?(event)
      return
    }
    switch event.keyCode {
    case 51, 117: onDelete?()
    case 36, 76: onNewline?()
    case 123...126: onMove?(event)
    case 49: onOpen?()
    default:
      if editable, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control),
        let scalar = event.characters?.unicodeScalars.first, scalar.value >= 32,
        !(0xF700...0xF8FF).contains(scalar.value)
      {
        onTyping?(event)
      } else {
        super.keyDown(with: event)
      }
    }
  }
  @objc func copy(_ sender: Any?) { onCopy?(false) }
  @objc func cut(_ sender: Any?) { onCopy?(true) }
  @objc func paste(_ sender: Any?) { onPaste?() }
  override func selectAll(_ sender: Any?) { onSelectAll?() }
  @objc func openPreview() { onOpen?() }
  @objc func openSystem() { onSelect?(); onSystemOpen?() }
  @objc func revealFile() { onRevealFile?() }
  @objc func editAttachmentLink() { onEditAttachmentLink?() }
  @objc func renameFile() { if canRename { onRename?() } }
  @objc func removeReference() { onDelete?() }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(renameFile) {
      return editable && canRename && url.map { FileManager.default.fileExists(atPath: $0.path) } == true
    }
    if item.action == #selector(editAttachmentLink) { return editable }
    if item.action == #selector(paste(_:)) { return editable && NativeApp.canPasteDocument() }
    if [#selector(cut(_:)), #selector(removeReference)].contains(item.action) { return editable }
    if [#selector(openPreview), #selector(openSystem)].contains(item.action) {
      if isRemote { return true }
      if kind == "math" { return item.action == #selector(openPreview) && editable }
      return url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }
    if item.action == #selector(revealFile) {
      return url.map { FileManager.default.fileExists(atPath: $0.path) } == true
    }
    return true
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    onSelect?()
    let menu = NSMenu()
    func add(_ title: String, _ action: Selector, _ key: String = "") {
      let item = menu.addItem(withTitle: NativeLanguage.text(title), action: action, keyEquivalent: key)
      item.target = self
      if key == " " || key == "\u{8}" { item.keyEquivalentModifierMask = [] }
    }
    if kind == "rule" || kind == "math" {
      if kind == "math" { add("编辑公式…", #selector(openPreview)) }
      add("复制", #selector(copy(_:)))
      add("剪切", #selector(cut(_:)))
      add(kind == "math" ? "删除公式" : "删除正文引用", #selector(removeReference))
      return menu
    }
    let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } == true
    if exists || isRemote {
      add("预览", #selector(openPreview), " ")
      add("打开", #selector(openSystem))
      if onRevealFile != nil { add("在访达中显示", #selector(revealFile)) }
      menu.addItem(.separator())
      add("剪切", #selector(cut(_:)), "x")
      add("复制", #selector(copy(_:)), "c")
    }
    owner?.installPasteItems(in: menu)
    menu.addItem(.separator())
    if exists && canRename { add("重命名", #selector(renameFile)) }
    else if onEditAttachmentLink != nil { add("编辑链接…", #selector(editAttachmentLink)) }
    add("从正文移除", #selector(removeReference), "\u{8}")
    return menu
  }
}
