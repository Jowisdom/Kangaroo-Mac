import AppKit
import KangarooCore

extension NativeApp {
  func clearMediaSelection() {
    if let gap = formulaGap {
      mediaViews.first(where: { $0.path == gap.path })?.gapAfter = nil
      formulaContainerGapMarker.removeFromSuperview()
      formulaGap = nil
    }
    guard let path = selectedMediaPath else { return }
    selectedMediaPath = nil
    mediaViews.first(where: { $0.path == path })?.selected = false
    syncAttachmentSidebarSelection()
  }
  func selectMedia(_ path: [Int]) {
    guard let card = mediaViews.first(where: { $0.path == path }) else { return }
    focused?.unmarkText()
    clearDocumentSelection()
    clearTableSelection()
    clearMediaSelection()
    focused = nil
    selectedMediaPath = path
    current?.attachmentSelectedKey = nil
    card.loadPreviewIfNeeded()
    card.selected = true
    syncAttachmentSidebarSelection()
    window.makeFirstResponder(card)
    refreshFormatTools()
  }
  func mediaRange(_ path: [Int]) -> DocumentSelection? {
    guard let session = current,
      let range = try? MediaEditing.range(in: session.document, path: path)
    else { return nil }
    return DocumentSelection(anchor: range.lowerBound, head: range.upperBound)
  }
  func deleteMedia() {
    guard let path = selectedMediaPath, let session = current else { return }
    if session.document.node(at: path).type == "kangarooBlockMath" { removeBlockFormula(at: path); return }
    let grouped = lastTypingStep?.canJoin(session, path: path, replacing: .init(location: 0, length: 1),
      now: ProcessInfo.processInfo.systemUptime) == true
    if grouped { session.undo.disableUndoRegistration() }
    defer { if grouped { session.undo.enableUndoRegistration() } }
    removeAttachmentReference(at: path)
  }
  func paragraphAfterMedia(at mediaPath: [Int]? = nil) {
    guard let path = mediaPath ?? selectedMediaPath, let session = current, session.store.warning == nil,
      let index = path.last
    else { return }
    if let text = focused, text.hasMarkedText() { text.unmarkText() }
    let parentPath = Array(path.dropLast())
    var document = session.document
    var parent = document.node(at: parentPath)
    var content = parent.children
    guard content.indices.contains(index) else { return }
    let appendToEditor = parentPath.isEmpty && index == content.count - 1
    let paragraph = JSONValue.paragraph()
    content.insert(paragraph, at: index + 1)
    parent["content"] = .array(content)
    document.replace(at: parentPath, with: parent)
    let insertion = EditorSelection(path: parentPath + [index + 1], range: NSRange(location: 0, length: 0))
    if appendToEditor {
      // Appending below the last card doesn't shift any existing block paths.
      // Keep its loaded thumbnail and player in the view hierarchy.
      change(document, session: session, rerender: false)
      render(paragraph, path: insertion.path, into: blocks)
      if let text = textViews.last { styleEditorSelection(text) }
      window.contentView?.layoutSubtreeIfNeeded()
      restoreSelection(insertion)
    } else {
      change(document, session: session, rerender: true, afterSelection: insertion)
    }
  }
  func beginMediaTyping() -> BlockTextView? {
    guard let session = current, session.store.warning == nil, let range = activeDocumentRange(),
      pendingComposition == nil
    else { return nil }
    do {
      let snapshot = InputComposition(
        session: session, original: session.document, selection: selection())
      let edit = try DocumentModel.replaceFitted(
        session.document, from: range.from, to: range.to,
        with: DocumentSlice(content: [.paragraph()]))
      pendingComposition = snapshot
      session.document = edit.document
      render()
      restoreSelection(point(for: range.from + 1))
      return focused
    } catch {
      show(error)
      return nil
    }
  }
  func moveFromMedia(forward: Bool, extending: Bool, skipGap: Bool = false) {
    guard
      let path = selectedMediaPath
        ?? mediaViews.first(where: { $0 === window.firstResponder })?.path,
      let session = current, let range = mediaRange(path)
    else { return }
    if !extending, !skipGap, let gap = formulaGapNextTo(path, after: forward) {
      selectFormulaGap(gap)
      return
    }
    let text = DocumentModel.textBlocks(in: session.document).filter {
      forward ? $0.start >= range.to : $0.start + $0.length <= range.from
    }
    let otherMedia = mediaViews.compactMap { card -> (NativeMediaCard, DocumentSelection)? in
      guard card.path != path, let candidate = mediaRange(card.path),
        forward ? candidate.from >= range.to : candidate.to <= range.from
      else { return nil }
      return (card, candidate)
    }.sorted { forward ? $0.1.from < $1.1.from : $0.1.to > $1.1.to }.first
    let target = forward ? text.first : text.last
    if let otherMedia,
      target == nil
        || (forward
          ? otherMedia.1.from < target!.start : otherMedia.1.to > target!.start + target!.length)
    {
      if extending {
        applyDocumentSelection(
          DocumentSelection(
            anchor: documentSelection?.anchor ?? (forward ? range.from : range.to),
            head: forward ? otherMedia.1.to : otherMedia.1.from))
      } else {
        selectMedia(otherMedia.0.path)
      }
    } else if let target {
      let position = target.start + (forward ? 0 : target.length)
      if extending {
        applyDocumentSelection(
          DocumentSelection(
            anchor: documentSelection?.anchor ?? (forward ? range.from : range.to), head: position))
      } else {
        restoreSelection(point(for: position))
      }
    }
  }
  func renderMedia(_ node: JSONValue, path: [Int], into parent: NSStackView, index: Int? = nil) {
    guard let session = current else { return }
    let reference = node["attrs"][node.type == "image" ? "src" : "href"].string
    let url = try? linkedMediaURL(reference, session: session)
    let reconnecting = !session.backgroundVideos.isEmpty && session.backgroundVideos[path] != nil
    let card = NativeMediaCard(
      node: node, path: path, url: url, editable: session.store.warning == nil,
      deferPreview: mediaViews.count >= 8 || reconnecting, deferContents: mediaViews.count >= 2)
    card.onDragEnd = { [weak self] in self?.editorScroll.showInsertionIndicator(nil) }
    card.onSelect = { [weak self, weak card] in
      guard let self, let card, self.current === session else { return }
      self.selectMedia(card.path)
    }
    card.onOpen = { [weak self, weak card] in
      card?.prepareFileControls()
      self?.previewAsset(reference, title: card?.titleLabel.stringValue ?? "附件", session: session)
    }
    card.onSystemOpen = { [weak self] in
      guard let self else { return }
      do {
        try self.dispatchLinkSystemAction(.open(self.linkedMediaURL(reference, session: session)))
      } catch { self.show(error) }
    }
    if let remote = RemoteMedia.address(reference) {
      configureWebPreview(card, url: remote, reference: reference, session: session)
    }
    card.canRename =
      (try? DocumentAssets.relativePath(reference))?.hasPrefix("attachments/") == true
    card.onRename = { [weak self, weak card] in
      guard let self, let card, let path = try? DocumentAssets.relativePath(reference) else {
        return
      }
      card.prepareFileControls()
      let label =
        node.type == "image"
        ? self.attachments.arrangedSubviews.first(where: {
          $0.identifier?.rawValue == DocumentAssets.encodedPath(path)
        }) ?? card.titleLabel
        : card.titleLabel
      self.beginAttachmentRename(path, session: session, label: label)
    }
    card.owner = self
    card.onCopy = { [weak self] cut in _ = self?.copyDocumentSelection(cut: cut) }
    if node.type != "horizontalRule", let asset = try? DocumentAssets.relativePath(reference) {
      card.onRevealFile = { [weak self] in
        guard let self else { return }
        do { try self.dispatchLinkSystemAction(.reveal(self.existingAttachment(asset, session: session))) }
        catch { self.show(error) }
      }
    }
    if MediaEditing.types.contains(node.type) {
      card.onEditAttachmentLink = { [weak self, weak card] in
        guard let card else { return }
        self?.showAttachmentLinkEditor(at: card.path, session: session)
      }
    }
    card.onPaste = { [weak self] in _ = self?.pasteDocument() }
    card.onDelete = { [weak self] in
      if self?.documentSelection != nil {
        _ = self?.replaceDocumentSelection(with: "")
      } else {
        self?.deleteMedia()
      }
    }
    card.onNewline = { [weak self] in self?.paragraphAfterMedia() }
    card.onDocumentNavigation = { [weak self, weak card] action in
      guard let self, let card, self.mediaViews.contains(where: { $0 === card }),
        self.current === session
      else { return false }
      return self.navigateDocument(action)
    }
    card.onGapKey = { [weak self] event in self?.handleFormulaGapKey(event) == true }
    card.onMove = { [weak self, weak card] event in
      guard let path = card?.path else { return }
      // v3's asset handler takes priority over the generic gap cursor on Right.
      if let self, event.keyCode == 124,
        event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty,
        ["image", "kangarooPdf", "kangarooAttachment"].contains(node.type),
        self.current === session, self.selectedMediaPath == path, session.store.warning == nil,
        let index = path.last {
        let next = Array(path.dropLast()) + [index + 1]
        if DocumentModel.isTextBlock(session.document.node(at: next)) {
          self.restoreSelection(EditorSelection(path: next, range: .init(location: 0, length: 0)))
        } else { self.paragraphAfterMedia(at: path) }
        return
      }
      let shifted = event.modifierFlags.contains(.shift)
      let horizontal = event.keyCode == 123 || event.keyCode == 124
      let shiftedFormula = shifted && node.type == "kangarooBlockMath"
      let forward = event.keyCode == 124 || event.keyCode == 125
      if shiftedFormula && !horizontal {
        self?.extendVerticallyFromFormula(at: path, forward: forward)
      } else {
        self?.moveFromMedia(forward: forward, extending: shifted && !shiftedFormula, skipGap: shiftedFormula)
      }
    }
    card.onTab = { [weak self] in self?.performTableTab(backward: $0) ?? false }
    card.onSelectAll = { [weak self] in self?.selectEntireDocument() }
    card.onTyping = { [weak self] event in self?.beginMediaTyping()?.keyDown(with: event) }
    card.onResize = { [weak self, weak card] width in
      guard let self, let card, self.mediaViews.contains(where: { $0 === card }),
        self.current === session, session.store.warning == nil
      else { return }
      do {
        let path = card.path
        let document = try MediaEditing.resize(session.document, path: path, width: width)
        self.change(document, session: session, rerender: false)
        card.setWidth(CGFloat(document.node(at: path)["attrs"]["width"].int))
      } catch { self.show(error) }
    }
    if ["kangarooPdf", "kangarooAttachment", "image"].contains(node.type) {
      _ = MediaCardRow(card: card, parent: parent, position: mediaPosition, characterWidth: typography.characterWidth, index: index)
    }
    else { parent.insertArrangedSubview(card, at: index ?? parent.arrangedSubviews.count) }
    if node.type == "horizontalRule" {
      card.onOpen = nil
      card.onSystemOpen = nil
      card.onResize = nil
      card.widthAnchor.constraint(equalTo: parent.widthAnchor, constant: -70).isActive = true
    } else if node.type == "kangarooBlockMath" {
      card.onOpen = { [weak self, weak card] in
        guard let self, let card, self.current === session,
          self.mediaViews.contains(where: { $0 === card }) else { return }
        self.openMathEditor(path: card.path, block: true)
      }
      card.onSystemOpen = nil
      card.onResize = nil
      card.widthAnchor.constraint(equalTo: parent.widthAnchor,
        constant: -(parent.edgeInsets.left + parent.edgeInsets.right)).isActive = true
    }
    card.widthAnchor.constraint(
      lessThanOrEqualTo: parent.widthAnchor,
      constant: -(parent.edgeInsets.left + parent.edgeInsets.right)
    ).isActive = true
    mediaViews.append(card)
  }
}
