import Foundation
import os

@MainActor
public final class RevisionDocument {
  public let language: SyntaxLanguage?
  public private(set) var text: TextRope
  public private(set) var roles: RoleRuns
  public private(set) weak var surface: (any TextSurface)?
  public var onRolesChange: ((IndexSet) -> Void)?
  public var onFocusChange: ((Bool) -> Void)?
  public var onViewportChange: (() -> Void)?
  public var onUserInput: (() -> Void)?

  private let inbox = AnalysisInbox()
  private var reception: SyntaxReception

  public init(text: String, name: URL, registry: LanguageRegistry) {
    language = SyntaxLanguage.detect(url: name)
    let rope = TextRope(text)
    self.text = rope
    roles = RoleRuns(length: rope.length)
    reception = SyntaxReception(
      text: rope, version: 0, language: language, registry: registry, inbox: inbox,
      quietDelay: SyntaxWorker.quietDelay)
    inbox.setWake { [weak self] in self?.receive() }
  }

  var releaseParts: @Sendable (OSAllocatedUnfairLock<ReleasedParts?>) -> Void =
    ReleasedParts.releaseInBackground

  deinit {
    let parcel = OSAllocatedUnfairLock<ReleasedParts?>(
      initialState: ReleasedParts(
        text: text, synced: TextRope(), roles: roles, syntax: reception.release()))
    text = TextRope()
    roles = RoleRuns(length: 0)
    releaseParts(parcel)
  }

  public func attach(_ surface: any TextSurface) {
    surface.isEditable = false
    surface.setIndentation(Indentation.detect(in: text.utf16))
    surface.setLineBreak(LineBreak.detect(in: text.utf16))
    self.surface = surface
    surface.delegate = self
  }

  public func detach() {
    if surface?.delegate === self { surface?.delegate = nil }
    surface = nil
  }

  public func setVisible(lines: [ClosedRange<Int>]) {
    reception.setVisible(lines)
  }

  public func prepareToShow(until deadline: DispatchTime) {
    guard reception.beginShowing(ready: isFirstColorReady) else { return }
    _ = wait(until: deadline) { $0.isFirstColorReady }
  }

  @discardableResult
  public func waitUntilCaughtUp(timeout: TimeInterval = 5) -> Bool {
    SyntaxReception.hurrying(reception.worker) {
      wait(until: .now() + timeout) { $0.reception.isComplete(at: 0) }
    }
  }

  private var isFirstColorReady: Bool { reception.isFirstColorReady(at: 0) }

  private func wait(until deadline: DispatchTime, _ done: (RevisionDocument) -> Bool) -> Bool {
    SyntaxReception.wait(on: inbox, until: deadline, receive: receive) { done(self) }
  }

  private func receive() {
    let contents = inbox.take()
    let changed = reception.receive(contents.syntax, roles: &roles) { $0 == 0 ? [] : nil }
    guard !changed.isEmpty else { return }
    surface?.rolesDidChange(changed)
    onRolesChange?(changed)
  }
}

extension RevisionDocument: TextSurfaceDelegate {
  public func surface(_ surface: any TextSurface, didChange edits: [TextEdit]) {
    preconditionFailure("リビジョンの文書の面は読むだけ")
  }

  public func surface(_ surface: any TextSurface, focusDidChange focused: Bool) {
    onFocusChange?(focused)
  }

  public func surfaceDidChangeViewport(_ surface: any TextSurface) {
    reception.setVisible(surface.viewport.lines)
    onViewportChange?()
  }

  public func surfaceDidReceiveUserInput(_ surface: any TextSurface) {
    onUserInput?()
  }

  public func surfaceDidChangeSelection(_ surface: any TextSurface) {}

  public func surfaceContent(_ surface: any TextSurface) -> SurfaceContent {
    rowSourceContent
  }
}

extension RevisionDocument: SurfaceRowSource {
  public var rowSourceContent: SurfaceContent {
    SurfaceContent(text: text, roles: roles, version: 0)
  }
}
