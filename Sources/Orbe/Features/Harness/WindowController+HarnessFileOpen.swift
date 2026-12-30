import AppKit
import OrbeEditorCore
import UniformTypeIdentifiers

extension WindowController {
  @MainActor
  func openHarnessFile(_ request: HarnessFileOpenRequest, cwd: String, from tab: WorkspaceTab) {
    guard let path = HarnessLocalPathReference.absolutePath(request.path, cwd: cwd) else {
      SystemBeep.ring()
      return
    }
    let link = UntrustedLink(localPath: path)
    let decision = link.decision
    switch HarnessFileOpenDecision.decide(decision, cwd: cwd) {
    case .open(let target):
      openHarnessTarget(target, position: request.position, in: tab)
    case .confirm(let confirmation):
      UntrustedLinkAlert.confirm(
        confirmation.url, display: link.displayString(for: .confirm(confirmation.url)),
        origin: .harness, language: localization.language, in: window,
        message: harnessConfirmMessage(for: confirmation)
      ) { [weak self, weak tab] in
        guard let self, let tab, store.workspaceIndex(of: tab) != nil else { return }
        switch confirmation.subject {
        case .target(let target): openHarnessTarget(target, position: request.position, in: tab)
        case .unclassified(let url): ExternalOpener.open(url)
        }
      }
    case .missing:
      SystemBeep.ring()
    case .block(let reason):
      UntrustedLinkAlert.block(
        reason, display: link.displayString(for: decision), copy: link.copyString,
        language: localization.language, in: window)
    }
  }

  @MainActor
  private func openHarnessTarget(
    _ target: UntrustedLink.Target, position: HarnessFileOpenRequest.Position?,
    in tab: WorkspaceTab
  ) {
    target.open { url, _ in
      let document: EditorDocument
      do {
        document = try faces(of: tab.group).openFile(url, countsAsOpened: true)
      } catch {
        SystemBeep.ring()
        return
      }
      let documentTarget = harnessDocumentTarget(at: position, in: document.text)
      showInEditor(tab)
      faces(of: tab.group).view.editor.revealOpened(document, at: documentTarget)
    }
  }

  private func harnessDocumentTarget(
    at position: HarnessFileOpenRequest.Position?, in text: TextRope
  ) -> DocumentTarget? {
    func lines(of line: HarnessFileOpenRequest.Line) -> UntrustedLink.LineTarget? {
      switch line {
      case .file(let lines): lines
      case .diff(let number, let newText):
        HarnessDiffLineLocator.line(for: number, in: newText, document: text).map { .line($0) }
      }
    }
    return switch position {
    case .pointed(let line): lines(of: line).map(DocumentTarget.pointed)
    case .suggested(let line): lines(of: line).map(DocumentTarget.suggested)
    case .heading(let heading): .heading(heading)
    case nil: nil
    }
  }

  private func harnessConfirmMessage(for confirmation: HarnessFileConfirmation) -> String? {
    let language = localization.language
    switch confirmation.reason {
    case .unclassified:
      return nil
    case .externalGitRepository:
      return L10n.string(.linkConfirmMessageExternalGitRepo, language)
    case .outsideWorkingLocation:
      guard let name = harnessHandlerName(for: confirmation.subject) else {
        return L10n.string(.linkConfirmMessageOutsideDefaultApp, language)
      }
      return L10n.format(.linkConfirmMessageOutside, language, name)
    }
  }

  private func harnessHandlerName(for subject: HarnessFileConfirmation.Subject) -> String? {
    let app: URL?
    switch subject {
    case .target(.text): return "Orbe"
    case .target(.folder): return "Finder"
    case .target(.typed(_, let type)):
      guard let handler = NSWorkspace.shared.urlForApplication(toOpen: type) else {
        return "Finder"
      }
      app = handler
    case .target(.url(let url)), .unclassified(let url):
      app = NSWorkspace.shared.urlForApplication(toOpen: url)
    }
    return app?.deletingPathExtension().lastPathComponent
  }
}
