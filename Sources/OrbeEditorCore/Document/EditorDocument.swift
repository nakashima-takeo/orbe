import CryptoKit
import Foundation
import os

@MainActor
public final class EditorDocument {
  public private(set) var url: URL
  public private(set) var language: SyntaxLanguage?
  public let surface: any TextSurface
  public private(set) var text: TextRope
  public private(set) var roles: RoleRuns
  private var log = EditLog()
  public var version: Int { log.version }
  public var isDirty: Bool { diskSync.isDirty }
  public var diskDigest: Data { Data(diskSync.snapshot.digest) }
  public var onDirtyChange: ((Bool) -> Void)?
  public private(set) var isDiskChanged = false {
    didSet { if isDiskChanged != oldValue { onDiskChange?(isDiskChanged) } }
  }
  public var onDiskChange: ((Bool) -> Void)?
  public var mayRecreateFolders: () -> Bool = { false }
  public var onFocusChange: ((Bool) -> Void)?
  public var baseline: String? {
    didSet {
      guard !utf8Equal(baseline, oldValue) else { return }
      restartHunks()
    }
  }
  public var comparisonPurpose = LineComparison.Purpose.marks {
    didSet {
      guard comparisonPurpose != oldValue else { return }
      restartHunks()
    }
  }
  private(set) var comparing = ComparisonReception()
  public var onHunksChange: ((HunksChange) -> Void)?
  public private(set) var indentation = Indentation.fallback
  public var onViewportChange: (() -> Void)?
  public var onSelectionChange: (() -> Void)?
  public var onTextChange: (([VersionedEdit]) -> Void)?
  public var onEdit: (() -> Void)?
  public var onAnalysis: ((AnalysisRequest, [NSRange]) -> Void)?

  private let inbox: AnalysisInbox
  private var reception: SyntaxReception
  private let analysis: DocumentAnalysis
  private var pendingRanges: [AnalysisRequest.Kind: (request: AnalysisRequest, version: Int)] = [:]
  private var diskSync: DiskSync {
    didSet { if isDirty != oldValue.isDirty { onDirtyChange?(isDirty) } }
  }
  private var isReplacingFromDisk = false
  private var isReceiving = false

  init(
    url: URL, contents: Contents, surface: any TextSurface, registry: LanguageRegistry,
    quietDelay: DispatchTimeInterval
  ) {
    self.url = url
    self.surface = surface
    language = SyntaxLanguage.detect(url: url)
    let text = TextRope(contents.text)
    self.text = text
    roles = RoleRuns(length: text.length)
    diskSync = DiskSync(.init(text: text, digest: contents.digest, hasBOM: contents.hasBOM))
    let inbox = AnalysisInbox()
    self.inbox = inbox
    reception = SyntaxReception(
      text: text, version: 0, language: language, registry: registry, inbox: inbox,
      quietDelay: quietDelay)
    analysis = DocumentAnalysis(inbox: inbox)
    inbox.setWake { [weak self] in self?.receive() }
    surface.delegate = self
    applyConventions()
  }

  var releaseParts: @Sendable (OSAllocatedUnfairLock<ReleasedParts?>) -> Void =
    ReleasedParts.releaseInBackground

  deinit {
    let parcel = OSAllocatedUnfairLock<ReleasedParts?>(
      initialState: ReleasedParts(
        text: text, synced: diskSync.releaseText(), roles: roles, syntax: reception.release()))
    text = TextRope()
    roles = RoleRuns(length: 0)
    releaseParts(parcel)
  }

  var syntax: SyntaxWorker? { reception.worker }

  var hasBeenShown: Bool { reception.hasBeenShown }

  public func analyze(_ request: AnalysisRequest) {
    pendingRanges[request.kind] = (request, version)
    analysis.post(request, text: text, version: version)
  }

  public static let firstColorsWait: TimeInterval = 0.05

  public func prepareToShow(
    until deadline: DispatchTime = .now() + EditorDocument.firstColorsWait
  ) {
    precondition(!isReceiving, "受け取りの知らせの中からは、初めて見せる前の待ちを始められない")
    guard reception.beginShowing(ready: isFirstColorReady) else { return }
    _ = wait(until: deadline) { $0.isFirstColorReady }
  }

  @discardableResult
  public func waitUntilCaughtUp(timeout: TimeInterval = 5) -> Bool {
    SyntaxReception.hurrying(syntax) { wait(until: .now() + timeout) { $0.isCaughtUp } }
  }

  private func wait(until deadline: DispatchTime, _ done: (EditorDocument) -> Bool) -> Bool {
    SyntaxReception.wait(on: inbox, until: deadline, receive: receive) { done(self) }
  }

  var isFirstColorReady: Bool { reception.isFirstColorReady(at: version) }

  var isCaughtUp: Bool {
    reception.isComplete(at: version) && diskSync.dirtiness != .checking && hunksAreCurrent
      && pendingRanges.isEmpty
  }

  public func move(to url: URL) {
    self.url = url
    let language = SyntaxLanguage.detect(url: url)
    guard language != self.language else { return }
    self.language = language
    releaseParts(
      OSAllocatedUnfairLock(
        initialState: reception.restart(
          text: text, version: version, language: language, roles: &roles)))
    if text.length > 0 { surface.rolesDidChange(IndexSet(integersIn: 0..<text.length)) }
    reception.setVisible(surface.viewport.lines)
  }

  private func applyConventions() {
    indentation = Indentation.detect(in: text.utf16)
    surface.setIndentation(indentation)
    surface.setLineBreak(LineBreak.detect(in: text.utf16))
  }

  public func save(force: Bool = false) throws {
    if !force {
      reconcileWithDisk()
      if isDiskChanged { throw EditorDocumentError.diskChanged(url) }
    }
    let hasBOM = diskSync.snapshot.hasBOM
    let data = (hasBOM ? Self.bom : Data()) + text.utf8Data()
    try write(data)
    diskSync.sync(.init(text: text, digest: SHA256.hash(data: data), hasBOM: hasBOM))
    isDiskChanged = false
    surface.markUndoBoundary()
  }

  public func reconcileWithDisk() {
    let onDisk: Contents
    do {
      onDisk = try Self.read(url)
    } catch EditorDocumentError.notUTF8 {
      isDiskChanged = true
      return
    } catch {
      isDiskChanged = false
      return
    }
    guard onDisk.digest != diskSync.snapshot.digest else {
      isDiskChanged = false
      return
    }
    if TextRope(onDisk.text).hasSameContent(as: text) {
      diskSync.sync(.init(text: text, digest: onDisk.digest, hasBOM: onDisk.hasBOM))
      isDiskChanged = false
      return
    }
    guard !isDirty else {
      isDiskChanged = true
      return
    }
    isReplacingFromDisk = true
    surface.replaceAll(with: onDisk.text)
    isReplacingFromDisk = false
    applyConventions()
    diskSync.sync(.init(text: text, digest: onDisk.digest, hasBOM: onDisk.hasBOM))
    surface.markUndoBoundary()
    isDiskChanged = false
  }

  private func restartHunks() {
    comparing.restart()
    requestHunks()
  }

  private func requestHunks() {
    guard let baseline else {
      announceHunks(changed: comparing.clear())
      return
    }
    comparing.request(at: version)
    analysis.postHunks(
      text: text, version: version, baseline: baseline, purpose: comparisonPurpose,
      generation: comparing.generation)
  }

  private func announceHunks(changed: Bool) {
    if changed { surface.setLineMarks(LineMarks(hunks: hunks)) }
    onHunksChange?(changed ? .changed : .arrived)
  }

  func edits(since version: Int) -> ArraySlice<VersionedEdit>? { log.edits(since: version) }

  private func receive() {
    isReceiving = true
    defer { isReceiving = false }
    let contents = inbox.take()
    let synced = contents.comparison.map { diskSync.settle($0, version: version) } ?? false
    let changedRoles = reception.receive(contents.syntax, roles: &roles) { log.edits(since: $0) }
    if let outcome = contents.hunks, outcome.generation == comparing.generation,
      let edits = log.edits(since: outcome.version)
    {
      announceHunks(
        changed: comparing.settle(
          outcome, base: baseline, purpose: comparisonPurpose, edits: edits))
    }
    for outcome in contents.ranges.values {
      guard let pending = pendingRanges[outcome.request.kind], pending.request == outcome.request,
        let edits = log.edits(since: outcome.version)
      else { continue }
      if pending.version == outcome.version { pendingRanges[outcome.request.kind] = nil }
      onAnalysis?(
        outcome.request,
        EditSweep.batches(applied: edits.map(\.edit)).reduce(outcome.ranges) { $1.track($0) })
    }
    discardSettledEdits()
    if !changedRoles.isEmpty { surface.rolesDidChange(changedRoles) }
    if synced, isDiskChanged { reconcileWithDisk() }
  }

  private func discardSettledEdits() {
    var oldest = version
    if let received = reception.receivedVersion { oldest = min(oldest, received) }
    if let recorded = comparing.recordsSince { oldest = min(oldest, recorded) }
    for pending in pendingRanges.values { oldest = min(oldest, pending.version) }
    log.discard(through: oldest)
  }
}

extension EditorDocument: TextSurfaceDelegate {
  public func surface(_ surface: any TextSurface, didChange edits: [TextEdit]) {
    guard !edits.isEmpty else { return }
    var applied: [VersionedEdit] = []
    applied.reserveCapacity(edits.count)
    for (edit, span) in EditSpan.applying(edits, to: text) {
      applied.append(apply(edit, at: span))
    }
    if !isReplacingFromDisk, diskSync.textDidChange(length: text.length) {
      analysis.postComparison(text: text, version: version, synced: diskSync.snapshot.text)
    }
    if baseline != nil {
      requestHunks()
      if comparing.track(through: applied) { announceHunks(changed: true) }
    }
    if syntax == nil, comparing.recordsSince == nil, pendingRanges.isEmpty {
      log.discard(through: version)
    }
    onTextChange?(applied)
    onEdit?()
  }

  private func apply(_ edit: TextEdit, at span: EditSpan) -> VersionedEdit {
    text.replace(edit.range, with: edit.replacement)
    let record = log.append(edit, at: span)
    roles.apply(edit)
    reception.worker?.post(record, text: text)
    return record
  }

  public func surfaceDidChangeViewport(_ surface: any TextSurface) {
    reception.setVisible(surface.viewport.lines)
    onViewportChange?()
  }
}
