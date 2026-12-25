import Foundation
import OrbeEditorCore

@MainActor
final class EditorSession {
  let surfaces: EditorSurfaces
  private(set) var root: String?
  private(set) var chosenScreen: EditorScreen?
  private(set) var defaultScreen: EditorScreen
  private(set) var items: [OpenDocument] = []
  var documents: [EditorDocument] { items.map(\.document) }
  private var previewDocument: EditorDocument?
  var previewURL: URL? { previewDocument?.url }
  var slots: [DiffSlot: DiffSlotState] = [:]
  var activeModes: [EditorScreen: DiffMode] = [:]
  private var held: [ObjectIdentifier: Held] = [:]
  var onChange: (() -> Void)?
  var onFocusChange: (() -> Void)?

  init(
    surfaces: EditorSurfaces, root: String? = nil, defaultScreen: EditorScreen,
    chosenScreen: EditorScreen? = nil
  ) {
    self.surfaces = surfaces
    self.root = root
    self.defaultScreen = defaultScreen
    self.chosenScreen = chosenScreen
  }

  var screen: EditorScreen { chosenScreen ?? defaultScreen }

  func selectScreen(_ screen: EditorScreen) {
    guard chosenScreen != screen else { return }
    chosenScreen = screen
    onChange?()
  }

  var activeDocument: EditorDocument? { items.first?.document }
  var activeURL: URL? { activeDocument?.url }

  func badge(of document: EditorDocument) -> GitStatus.Badge? {
    held[ObjectIdentifier(document)]?.link.badge
  }

  func documentStack(of document: EditorDocument) -> DocumentStack {
    entry(of: document).stack
  }

  func document(at url: URL) -> EditorDocument? { index(of: url).map { items[$0].document } }

  private func index(of url: URL) -> Int? { items.firstIndex { $0.document.url == url } }

  var heldDocuments: [EditorDocument] {
    documents + diffDocuments.filter { document in !documents.contains { $0 === document } }
  }

  func holds(_ document: EditorDocument) -> Bool {
    documents.contains { $0 === document } || diffDocuments.contains { $0 === document }
  }

  func documentsToDiscard() -> [EditorDocument] { documents.filter(\.isDirty) }

  func restore(paths: [String], active: String, preview: String?) {
    let before = items.count
    let previewURL = preview.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
    for path in paths {
      let url = locate(URL(fileURLWithPath: path))
      if index(of: url) == nil, let document = try? document(for: url) {
        items.append(item(document))
        if previewDocument == nil, url == previewURL { previewDocument = document }
      }
      if let index = index(of: url) { items[index].countAsOpened() }
    }
    guard items.count > before else { return }
    if before == 0 { moveToFront(URL(fileURLWithPath: active).resolvingSymlinksInPath()) }
    settlePreview()
    onChange?()
  }

  @discardableResult
  func open(
    _ url: URL, as mode: OpenMode, form: DocumentForm? = nil, countsAsOpened: Bool = false
  ) throws -> EditorDocument {
    let url = locate(url)
    let existing = items.first { $0.document.url == url }
    let item = try existing ?? self.item(document(for: url), form: form)
    if countsAsOpened { item.countAsOpened() }
    if existing == nil { place(item, as: mode) } else { focus(url, as: mode, form: form) }
    return item.document
  }

  private func focus(_ url: URL, as mode: OpenMode, form: DocumentForm? = nil) {
    let pins = mode == .pinned && previewURL == url
    let changesForm = form.map { changeForm(of: url, to: $0) } ?? false
    guard pins || changesForm || activeURL != url else { return }
    if pins { previewDocument = nil }
    moveToFront(url)
    onChange?()
  }

  private func place(_ item: OpenDocument, as mode: OpenMode) {
    let mode = item.document.isDirty ? .pinned : mode
    var replaced: EditorDocument?
    if mode == .preview, let old = previewDocument,
      let index = items.firstIndex(where: { $0.document === old })
    {
      replaced = items.remove(at: index).document
    }
    items.insert(item, at: 0)
    if mode == .preview { previewDocument = item.document }
    release(replaced)
    onChange?()
  }

  func activate(_ url: URL) {
    guard let index = index(of: url) else { return }
    items[index].countAsOpened()
    focus(url, as: .preview)
  }

  private func moveToFront(_ url: URL) {
    guard let index = index(of: url), index > 0 else { return }
    items.insert(items.remove(at: index), at: 0)
  }

  func pin(_ url: URL) {
    guard previewURL == url else { return }
    previewDocument = nil
    onChange?()
  }

  func close(_ urls: [URL]) {
    let closing = Set(urls)
    let closed = documents.filter { closing.contains($0.url) }
    guard !closed.isEmpty else { return }
    remove(closed)
    for document in closed { discard(document) }
    onChange?()
  }

  func remove(_ closed: [EditorDocument]) {
    let ids = Set(closed.map(ObjectIdentifier.init))
    items.removeAll { ids.contains(ObjectIdentifier($0.document)) }
    if let previewDocument, ids.contains(ObjectIdentifier(previewDocument)) {
      self.previewDocument = nil
    }
  }

  private func discard(_ closed: EditorDocument) {
    guard closed.isDirty, changesDiffLists.contains(where: { $0.diff(using: closed) != nil })
    else { return release(closed) }
    held[ObjectIdentifier(closed)] = nil
    remakeDiffs(using: closed)
  }

  func relocate(_ document: EditorDocument, to url: URL) {
    let stack = entry(of: document).stack
    document.move(to: url)
    own(document, Held(link: DocumentLink(document: document), stack: stack))
    guard let index = items.firstIndex(where: { $0.document === document }) else { return }
    items[index] = items[index].moved(surfaces: surfaces)
  }

  func release(_ document: EditorDocument?) {
    guard let document, !holds(document) else { return }
    held[ObjectIdentifier(document)] = nil
  }

  func document(for url: URL) throws -> EditorDocument {
    let url = locate(url)
    if let existing = document(at: url) { return existing }
    if let existing = diffDocuments.first(where: { $0.url == url }) { return existing }
    let contents = try EditorDocument.read(url)
    guard let surface = surfaces.make(), let stack = surfaces.makeStack(.document) else {
      throw EditorSurfaceError.noMetalDevice
    }
    let document = EditorDocument(
      url: url, contents: contents, surface: surface, registry: surfaces.registry)
    own(
      document,
      Held(
        link: DocumentLink(document: document),
        stack: DocumentStack(document: document, stack: stack)))
    return document
  }

  private func own(_ document: EditorDocument, _ entry: Held) {
    document.onDirtyChange = { [weak self, weak document] _ in
      guard let self, let document else { return }
      for list in changesDiffLists { list.diff(using: document)?.documentDirtyDidChange() }
      if document.isDirty, !items.contains(where: { $0.document === document }) {
        items.insert(item(document), at: min(1, items.count))
      }
      settlePreview()
      onChange?()
    }
    document.onDiskChange = { [weak self] _ in self?.onChange?() }
    document.onFocusChange = { [weak self] _ in self?.onFocusChange?() }
    document.mayRecreateFolders = { [weak self, weak link = entry.link] in
      guard let self, let link else { return false }
      return mayRecreateFolders(of: link)
    }
    entry.link.onBadgeChange = { [weak self] in self?.onChange?() }
    held[ObjectIdentifier(document)] = entry
  }

  private func settlePreview() {
    if previewDocument?.isDirty == true { previewDocument = nil }
  }

  func form(of url: URL) -> DocumentForm? {
    guard surfaces.format(of: url) != nil else { return nil }
    return index(of: url).map { items[$0].form }
  }

  func setForm(_ form: DocumentForm, of url: URL) {
    if changeForm(of: url, to: form) { onChange?() }
  }

  private func changeForm(of url: URL, to form: DocumentForm) -> Bool {
    guard let index = index(of: url), items[index].form != form else { return false }
    items[index] = items[index].replacing(form: form, surfaces: surfaces)
    return items[index].form == form
  }

  private func item(_ document: EditorDocument, form: DocumentForm? = nil) -> OpenDocument {
    OpenDocument(
      documentStack(of: document), form: form, remoteImages: RemoteImages(), surfaces: surfaces)
  }

  func rootDidChange(to root: String, defaultScreen: EditorScreen) {
    self.root = root
    releaseDiffs()
    self.defaultScreen = defaultScreen
    onChange?()
  }

  func adopt(from other: EditorSession) {
    other.releaseDiffs()
    guard !other.items.isEmpty else { return }
    for document in other.documents { locate(other.locate(document.url)) }
    let winners = settleDocuments(from: other)
    for item in other.items where index(of: item.document.url) == nil {
      items.append(item)
      if item.document === other.previewDocument, previewDocument == nil {
        previewDocument = item.document
      }
    }
    replaceLosers(with: winners)
    var used = Set(documents.map(ObjectIdentifier.init))
    for document in diffDocuments { used.insert(ObjectIdentifier(document)) }
    held = held.filter { used.contains($0.key) }
    other.items = []
    other.held = [:]
    other.previewDocument = nil
    settlePreview()
    for list in changesDiffLists { list.settle() }
    onChange?()
  }

  private func settleDocuments(from other: EditorSession) -> [URL: EditorDocument] {
    var winners: [URL: EditorDocument] = [:]
    for document in other.documents {
      let entry = other.entry(of: document)
      guard
        let mine = self.document(at: document.url)
          ?? diffDocuments.first(where: { $0.url == document.url })
      else {
        own(document, entry)
        continue
      }
      let theirs = document.isDirty && !mine.isDirty
      winners[document.url] = theirs ? document : mine
      if theirs { own(document, entry) }
    }
    return winners
  }

  private func replaceLosers(with winners: [URL: EditorDocument]) {
    for (index, old) in items.enumerated() {
      guard let winner = winners[old.document.url], winner !== old.document else { continue }
      items[index] = old.replacing(stack: documentStack(of: winner), surfaces: surfaces)
      if old.document === previewDocument { previewDocument = winner }
    }
    for list in changesDiffLists { list.replaceDocuments(with: winners) }
  }

  private func entry(of document: EditorDocument) -> Held {
    guard let entry = held[ObjectIdentifier(document)] else {
      preconditionFailure("持ち物は、セッションが持っている文書にだけ在る")
    }
    return entry
  }

  func prepareSurfaces() {
    surfaces.prepare()
  }
}

private struct Held {
  let link: DocumentLink
  let stack: DocumentStack
}
