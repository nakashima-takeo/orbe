import AppKit
import SwiftUI

struct TerminalStatusNotice: Equatable {
  enum Mark {
    case working
    case warning
    case error
  }

  enum Detail: Equatable {
    case key(L10nKey)
    case format(L10nKey, String)
    case verbatim(String)
  }

  enum Recovery {
    case forceQuit
    case reopen
    case retry

    fileprivate var title: L10nKey {
      switch self {
      case .forceQuit: .terminalStatusForceQuitAction
      case .reopen: .terminalStatusReopenAction
      case .retry: .terminalStatusRetryAction
      }
    }
  }

  let mark: Mark
  let title: L10nKey
  var details: [Detail] = []
  var recovery: Recovery?
  let takesKeys: Bool

  func text(_ localization: LocalizationStore) -> String {
    ([.key(title)] + details).map { $0.text(localization) }.joined(separator: "\n")
  }
}

extension TerminalStatusNotice {
  init?(_ status: TerminalStatus) {
    switch status {
    case .available, .lost:
      return nil
    case .preparing:
      self.init(mark: .working, title: .terminalStatusPreparingTitle, takesKeys: false)
    case .notResponding(let hasRunningShells):
      self.init(
        mark: .warning, title: .terminalStatusNotRespondingTitle,
        details: [.key(.terminalStatusNotRespondingDetail)]
          + (hasRunningShells ? [.key(.terminalStatusForceQuitDetail)] : []),
        recovery: .forceQuit, takesKeys: false)
    case .hostStopped:
      self.init(
        mark: .error, title: .terminalStatusHostStoppedTitle,
        details: [.key(.terminalStatusHostStoppedDetail)],
        recovery: .reopen, takesKeys: true)
    case .hostLaunchFailed(let failure):
      self.init(
        mark: .error, title: .terminalStatusHostLaunchFailedTitle, details: [Detail(failure)],
        recovery: .retry, takesKeys: true)
    case .launchFailed(let failure):
      self.init(
        mark: .error, title: .terminalStatusLaunchFailedTitle, details: [Detail(failure)],
        takesKeys: true)
    case .disconnected:
      self.init(
        mark: .error, title: .terminalStatusDisconnectedTitle,
        details: [.key(.terminalStatusDisconnectedDetail)], takesKeys: false)
    }
  }
}

extension TerminalStatusNotice.Detail {
  fileprivate init(_ failure: TerminalStatus.HostLaunchFailure) {
    switch failure {
    case .notBundled:
      self = .key(.terminalStatusHostNotBundledDetail)
    case .rejected(let reason):
      self = .verbatim(reason)
    case .endsAtLaunch(let stateDirectory):
      self = .format(.terminalStatusHostEndsAtLaunchDetail, stateDirectory.path)
    }
  }

  fileprivate init(_ failure: TerminalStatus.LaunchFailure) {
    switch failure {
    case .rejected(let reason):
      self = .verbatim(reason)
    case .unreadableInput:
      self = .key(.terminalStatusUnreadableInputDetail)
    }
  }

  fileprivate func text(_ localization: LocalizationStore) -> String {
    switch self {
    case .key(let key): localization.string(key)
    case .format(let key, let argument): localization.format(key, argument)
    case .verbatim(let text): text
    }
  }
}

struct TerminalStatusView: View {
  var notice: TerminalStatusNotice
  var translucency = ChromeTranslucency()
  var localization = LocalizationStore(language: .systemDefault)
  let onRecover: () -> Void

  var body: some View {
    TabStatePanel(
      title: localization.string(notice.title),
      detail: notice.details.map { $0.text(localization) }.joined(separator: "\n"),
      action: action
    ) {
      mark
    }
    .background(translucency.baseFill)
  }

  private var action: TabStateAction? {
    notice.recovery.map {
      TabStateAction(
        title: localization.string($0.title), isDestructive: $0 == .forceQuit,
        isFocusable: notice.takesKeys, perform: onRecover)
    }
  }

  @ViewBuilder
  private var mark: some View {
    switch notice.mark {
    case .working:
      StatusGlyphView(kind: .working, size: Theme.Space.bar)
    case .warning:
      MarkGlyph(kind: .warning, width: Theme.Space.bar, color: Color.theme.conflict)
    case .error:
      MarkGlyph(kind: .errorCircle, width: Theme.Space.bar, color: Color.theme.danger)
    }
  }
}

final class TerminalStatusFront: SurfaceFrontView<TerminalStatusView> {
  var onClick: (() -> Void)?
  var onWindowCommand: ((WindowCommand) -> Void)?

  override var acceptsFirstResponder: Bool { rootView.notice.takesKeys }

  // 説明の文字を選ぶと、フォーカスは中の文字の部品に移る。
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard !isHiddenOrHasHiddenAncestor,
      let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self),
      let command = Keybindings.chromeAction(for: event)?.windowCommand
    else { return super.performKeyEquivalent(with: event) }
    onWindowCommand?(command)
    return true
  }

  override func keyDown(with event: NSEvent) {
    guard rootView.notice.takesKeys, rootView.notice.recovery != nil, !event.isARepeat,
      event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
      event.specialKey == .carriageReturn || event.specialKey == .enter
    else { return }
    rootView.onRecover()
  }

  override func mouseDown(with event: NSEvent) { onClick?() }
}

#if DEBUG
  enum TerminalStatusFixtures {
    static let statuses: [(name: String, status: TerminalStatus)] = [
      ("preparing", .preparing),
      ("not-responding", .notResponding(hasRunningShells: false)),
      ("not-responding-running", .notResponding(hasRunningShells: true)),
      ("host-stopped", .hostStopped),
      ("host-not-bundled", .hostLaunchFailed(.notBundled)),
      (
        "host-rejected",
        .hostLaunchFailed(
          .rejected(reason: "The operation couldn’t be completed. Operation not permitted"))
      ),
      (
        "host-ends-at-launch",
        .hostLaunchFailed(
          .endsAtLaunch(
            stateDirectory: URL(fileURLWithPath: "/Users/me/Library/Application Support/Orbe")))
      ),
      ("launch-rejected", .launchFailed(.rejected(reason: "Resource temporarily unavailable"))),
      ("unreadable-input", .launchFailed(.unreadableInput)),
      ("disconnected", .disconnected),
    ]

    @MainActor static func gallery(language: Language) -> some View {
      LazyVGrid(columns: [GridItem(), GridItem()], spacing: Theme.Space.bar) {
        ForEach(statuses, id: \.name) { name, status in
          VStack(alignment: .leading, spacing: Theme.Space.hair) {
            Text(name)
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
            if let notice = TerminalStatusNotice(status) {
              TerminalStatusView(
                notice: notice, localization: LocalizationStore(language: language), onRecover: {}
              )
              .frame(height: 220)
            }
          }
        }
      }
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
    }
  }

  #Preview("TerminalStatus — states") {
    TerminalStatusFixtures.gallery(language: .ja)
      .frame(width: 960, height: 1320)
  }
#endif
