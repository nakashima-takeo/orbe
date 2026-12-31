import CoreImage.CIFilterBuiltins
import SwiftUI

@MainActor
enum RemoteRegistrationState {
  case ready(code: CGImage, offer: RegistrationOffer)
  case expired
  case unavailable(String)

  static let pixelsPerModule: CGFloat = 6

  init(_ access: RemoteAccess, l10n: LocalizationStore) {
    if let offer = access.offer, let text = try? access.registrationInfo?.text(),
      let code = Self.code(text)
    {
      self = .ready(code: code, offer: offer)
    } else if access.offer == nil {
      self = .expired
    } else if access.status == .noTailnet {
      self = .unavailable(l10n.string(.settingsRemoteAccessRegisterNoTailnet))
    } else {
      self = .unavailable(RemoteAccessRows.statusText(access.status, l10n: l10n))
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
      case .expired:
        note(.settingsRemoteAccessPowerNote)
        label(l10n.string(.settingsRemoteAccessExpired))
      case .unavailable(let message):
        Text(message)
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.textPrimary)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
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
