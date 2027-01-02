import CoreImage.CIFilterBuiltins
import OrbeRemoteWire
import SwiftUI

@MainActor
enum RemoteRegistrationState {
  case ready(code: CGImage, offer: RegistrationOffer)
  case confirming(PendingRegistration.Candidate, isConnected: Bool)
  case registered(PendingRegistration.Candidate)
  case ended(L10nKey)
  case failed(String)
  case unavailable(String, offer: RegistrationOffer?)
  case setup(RelayStage)
  case setupFailed(RelaySetupFailure)
  case relayFailed(RelayConnector.Status, offer: RegistrationOffer?)

  static let pixelsPerModule: CGFloat = 6

  init(
    _ access: RemoteAccess, job: RelayInstaller.State, connecting: RelayStage,
    l10n: LocalizationStore
  ) {
    if let stage = job.stage(in: access.relay?.account.name) {
      self = .setup(stage)
      return
    }
    if let failure = job.setupFailure {
      self = .setupFailed(failure)
      return
    }
    switch access.registration {
    case .registered(let candidate, _):
      self =
        access.newDevice == nil ? .ended(.settingsRemoteAccessUnregistered) : .registered(candidate)
    case .offered(let offer):
      if let pending = offer.pending, let candidate = pending.candidate {
        self = .confirming(candidate, isConnected: pending.visitor != nil)
      } else if let text = try? access.registrationInfo?.text(), let code = Self.code(text) {
        self = .ready(code: code, offer: offer)
      } else {
        self = Self.waiting(access.status, offer: offer, connecting: connecting, l10n: l10n)
      }
    case .preparing:
      self = Self.waiting(access.status, offer: nil, connecting: connecting, l10n: l10n)
    case .ended(.declined): self = .ended(.settingsRemoteAccessDeclined)
    case .ended(.triedTooOften): self = .ended(.settingsRemoteAccessTriedTooOften)
    case .ended(.keyFailed(let reason)):
      self = .failed(l10n.format(.settingsRemoteAccessKeyFailed, reason))
    case .ended(.expired), nil: self = .ended(.settingsRemoteAccessExpired)
    }
  }

  private static func waiting(
    _ status: RemoteAccess.Status, offer: RegistrationOffer?, connecting: RelayStage,
    l10n: LocalizationStore
  ) -> Self {
    switch status {
    case .relay(.connecting), .relay(.waiting), .relay(.unreachable): .setup(connecting)
    case .relay(let status): .relayFailed(status, offer: offer)
    case .noTailnet:
      .unavailable(l10n.string(.settingsRemoteAccessRegisterNoTailnet), offer: offer)
    case .off, .noDevice, .listening, .portInUse, .failed:
      .unavailable(RemoteAccessRows.statusText(status, l10n: l10n), offer: offer)
    }
  }

  var isAboutNumber: Bool {
    switch self {
    case .confirming, .registered: true
    default: false
    }
  }

  func offers(_ alternative: RemoteRoute) -> Bool {
    switch self {
    case .ready: alternative == .relay
    case .unavailable, .setupFailed, .relayFailed,
      .setup(.authorizing), .setup(.connecting):
      true
    case .confirming, .registered, .ended, .failed, .setup(.installing), .setup(.uninstalling):
      false
    }
  }

  var hasBody: Bool {
    switch self {
    case .setup, .setupFailed, .relayFailed: false
    case .ready, .confirming, .registered, .ended, .failed, .unavailable: true
    }
  }

  static func code(_ text: String) -> CGImage? {
    let generator = CIFilter.qrCodeGenerator()
    generator.message = Data(text.utf8)
    generator.correctionLevel = "M"
    let enlarged = generator.outputImage?.samplingNearest()
      .transformed(by: CGAffineTransform(scaleX: pixelsPerModule, y: pixelsPerModule))
    return enlarged.flatMap { CIContext().createCGImage($0, from: $0.extent) }
  }
}

struct RemoteRegistrationView: View {
  private static let imageScale: CGFloat = 2
  // CIQRCodeGenerator の画像の周りには、1 マスの余白が付いている。
  private static let addedQuietZone = 3 * RemoteRegistrationState.pixelsPerModule / imageScale

  let state: RemoteRegistrationState
  let clock: TimerClock

  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(spacing: Theme.Space.beat) {
      switch state {
      case .ready(let code, let offer):
        VStack(spacing: Theme.Space.tick) {
          note(.settingsRemoteAccessScanNote)
          note(.settingsRemoteAccessKeepOpenNote)
          note(.settingsRemoteAccessPowerNote)
        }
        codeView(code)
        remaining(of: offer)
      case .confirming(let candidate, let isConnected):
        note(.settingsRemoteAccessConfirmNote)
        number(candidate.code)
        if !isConnected { label(l10n.string(.settingsRemoteAccessReconnecting)) }
      case .registered(let candidate):
        note(.settingsRemoteAccessApproved)
        number(candidate.code)
      case .ended(let reason):
        note(.settingsRemoteAccessPowerNote)
        label(l10n.string(reason))
      case .failed: note(.settingsRemoteAccessPowerNote)
      case .unavailable(let message, _):
        Text(message)
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.textPrimary)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      case .setup, .setupFailed, .relayFailed: EmptyView()
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Theme.Space.bar)
    .padding(.vertical, Theme.Space.beat)
  }

  private func note(_ key: L10nKey) -> some View {
    Text(l10n.string(key))
      .font(Font.theme.bodySmall)
      .lineSpacing(3)
      .foregroundStyle(Color.theme.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func number(_ code: ConfirmationCode) -> some View {
    Text("\(code.digits.prefix(3)) \(code.digits.suffix(3))")
      .font(Font.theme.display)
      .monospacedDigit()
      .foregroundStyle(Color.theme.textPrimary)
  }

  private func codeView(_ code: CGImage) -> some View {
    Image(decorative: code, scale: Self.imageScale)
      .interpolation(.none)
      .padding(Self.addedQuietZone)
      .background(Color.white)
      .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
  }

  private func remaining(of offer: RegistrationOffer) -> some View {
    VisibleTimelineView(.periodic(from: offer.startedAt, by: 1)) { _ in
      let seconds = Int(max(0, offer.deadline - clock.now()).rounded(.up))
      label(
        l10n.format(
          .settingsRemoteAccessRemaining,
          Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))))
    }
  }

  private func label(_ text: String) -> some View {
    Text(text)
      .font(Font.theme.meta)
      .monospacedDigit()
      .foregroundStyle(Color.theme.textMuted)
  }
}
