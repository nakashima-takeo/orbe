import AppKit
import OrbeEditorCore
import UniformTypeIdentifiers

/// ハーネスのログと回答の本文が指すファイルを開く。開けないときは面を切り替えない。
extension WindowController {
  @MainActor
  func openHarnessFile(_ request: HarnessFileOpenRequest, cwd: String, from tab: WorkspaceTab) {
    guard let path = HarnessLocalPathReference.absolutePath(request.path, cwd: cwd) else {
      NSSound.beep()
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
        case .unclassified(let url): NSWorkspace.shared.open(url)
        }
      }
    case .missing:
      NSSound.beep()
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
        document = try tab.group.openFile(url, countsAsOpened: true)
      } catch {
        NSSound.beep()
        return
      }
      let documentTarget = harnessDocumentTarget(at: position, in: document.text)
      showInEditor(tab)
      tab.group.view.editor.revealOpened(document, at: documentTarget)
    }
  }

  /// 本文 `text` の中の、`position` が指す所。行が決まらなければ `nil`。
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

  /// 確認シートの説明文。`nil` は、開くアプリ名を示す共通の文言。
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

  /// 開くアプリの名前。`UntrustedLink.Target.open` の開き先に合わせる。
  private func harnessHandlerName(for subject: HarnessFileConfirmation.Subject) -> String? {
    let workspace = NSWorkspace.shared
    let app: URL?
    switch subject {
    case .target(.text): return "Orbe"
    case .target(.folder): return "Finder"
    case .target(.typed(_, let type)):
      guard let handler = workspace.urlForApplication(toOpen: type) else { return "Finder" }
      app = handler
    case .target(.url(let url)), .unclassified(let url):
      app = workspace.urlForApplication(toOpen: url)
    }
    return app?.deletingPathExtension().lastPathComponent
  }
}
