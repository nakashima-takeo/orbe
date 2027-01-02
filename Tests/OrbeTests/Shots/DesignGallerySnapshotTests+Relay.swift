import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderRelaySnapshots(dir: URL) throws {
    for language in [Language.ja, .en] {
      try writeAuthorization(language, dir: dir)
      try writeConnection(language, dir: dir)
      try writeTailscale(language, dir: dir)
      try writeRelayPage(language, dir: dir)
      try writeChangeWhileOff(language, dir: dir)
      try writeLeftovers(language, dir: dir)
    }
  }

  private func makeSettings(
    _ language: Language, isRegistered: Bool = false
  ) throws -> RelaySettings {
    let keys = PushKeyStore(directory: TestScratch.caseDir)
    let settings = try RelaySettings(language: language, pushKeys: keys)
    if isRegistered { _ = try settings.mac.register() }
    return settings
  }

  // 「デバイスを登録」から、許可・設置・QR コードまで。
  private func writeAuthorization(_ language: Language, dir: URL) throws {
    let settings = try makeSettings(language)
    defer { settings.stop() }
    settings.open()
    try write(settings, language, height: 420, name: "list_first", dir: dir)
    try write(settings, language, height: 420, name: "list_first", width: 400, dir: dir)
    settings.palette.render.onActivate()
    try write(settings, language, height: 400, name: "choice", dir: dir)
    try write(settings, language, height: 480, name: "choice", width: 400, dir: dir)
    settings.palette.render.onActivate()
    try write(settings, language, height: 340, name: "authorizing", dir: dir)
    try write(settings, language, height: 400, name: "authorizing", width: 400, dir: dir)
    settings.returnToOrbe()
    settings.mac.clock.advance(by: 60)
    try write(settings, language, height: 440, name: "authorizing_overdue", dir: dir)
    try RelaySettings.answerAuthorization(["error": "access_denied"])
    settings.waitForFailure()
    try write(settings, language, height: 320, name: "denied", dir: dir)
    settings.palette.render.onActivate()
    settings.mac.clock.advance(by: 10 * 60)
    try write(settings, language, height: 380, name: "timed_out", dir: dir)
    settings.palette.render.onActivate()
    settings.cloudflare.accounts.append(.init(id: "second", name: "Second"))
    try RelaySettings.answerAuthorization()
    settings.waitForFailure()
    try write(settings, language, height: 320, name: "several_accounts", dir: dir)
    settings.cloudflare.accounts.removeLast()
    settings.palette.render.onActivate()
    settings.cloudflare.faults[.accounts] = [.held]
    try RelaySettings.answerAuthorization()
    pumpMain(until: { settings.cloudflare.held == 1 })
    try write(settings, language, height: 240, name: "installing", dir: dir)
    settings.mac.clock.advance(by: 2 * 60)
    settings.waitForFailure()
    settings.palette.render.onActivate()
    try RelaySettings.answerAuthorization()
    settings.waitForCode()
    try write(settings, language, height: 620, name: "installed", dir: dir)
  }

  private func writeConnection(_ language: Language, dir: URL) throws {
    let settings = try makeSettings(language)
    defer { settings.stop() }
    try settings.saveRelay()
    settings.open()
    settings.relay.refusal = .init(status: 503)
    settings.palette.render.onActivate()
    settings.palette.render.onActivate()
    try write(settings, language, height: 280, name: "connecting", dir: dir)
    settings.mac.clock.advance(by: 60)
    try write(settings, language, height: 300, name: "connecting_overdue", dir: dir)
    let refusals: KeyValuePairs<RelayConnector.Status, StandInRelay.Refusal> = [
      .missing: .init(status: 404),
      .refused: .init(status: 403, reason: "refused"),
      .limitReached: .init(status: 429),
    ]
    for (status, refusal) in refusals {
      settings.relay.refusal = refusal
      settings.mac.network.change()
      pumpMain(until: { settings.mac.access.status == .relay(status) })
      try write(settings, language, height: 400, name: "connecting_\(status)", dir: dir)
    }
  }

  private func writeTailscale(_ language: Language, dir: URL) throws {
    let settings = try makeSettings(language)
    defer { settings.stop() }
    settings.open()
    settings.palette.render.onActivate()
    settings.palette.render.onDown()
    settings.palette.render.onActivate()
    settings.waitForCode()
    try write(settings, language, height: 760, name: "code_by_tailscale", dir: dir)
    settings.mac.monitor.change(to: nil)
    try write(settings, language, height: 400, name: "no_tailnet", dir: dir)
  }

  private func writeRelayPage(_ language: Language, dir: URL) throws {
    let settings = try makeSettings(language, isRegistered: true)
    defer { settings.stop() }
    settings.open()
    try write(settings, language, height: 380, name: "list_tailscale", dir: dir)
    settings.palette.render.selected = 2
    settings.palette.render.onActivate()
    try write(settings, language, height: 400, name: "change_to_relay", dir: dir)
    settings.palette.render.onEscape()
    try settings.saveRelay(programHash: Data([1]))
    settings.palette.render.onActivate()
    settings.palette.render.onActivate()
    settings.waitForCode()
    try write(settings, language, height: 620, name: "changed", dir: dir)
    settings.palette.render.onEscape()
    try write(settings, language, height: 420, name: "list_relay", dir: dir)
    settings.palette.render.selected = 2
    settings.palette.render.onActivate()
    try write(settings, language, height: 320, name: "change_to_tailscale", dir: dir)
    settings.palette.render.onEscape()
    let peers = settings.mac.access.expectedPeers
    let device = settings.mac.access.devices[0]
    while !settings.mac.access.hasRepeatedFailures(device) {
      _ = peers.record(.mismatched, of: device.linkSecret.registrationId)
    }
    settings.relay.refusal = .init(status: 404)
    // 1 秒に開く本数の上限を超えないようにする。
    settings.mac.clock.advance(by: 1)
    settings.mac.network.change()
    pumpMain(until: { settings.mac.access.status == .relay(.missing) })
    try write(settings, language, height: 460, name: "list_missing", dir: dir)
    try write(settings, language, height: 520, name: "list_missing", width: 400, dir: dir)
    settings.palette.render.selected = 3
    settings.palette.render.onActivate()
    try write(settings, language, height: 480, name: "page_missing", dir: dir)
    settings.relay.refusal = nil
    settings.mac.network.change()
    pumpMain(until: { settings.mac.access.status == .relay(.waiting) })
    try write(settings, language, height: 480, name: "page", dir: dir)
    try write(settings, language, height: 560, name: "page", width: 400, dir: dir)
    settings.palette.render.onActivate()
    try write(settings, language, height: 300, name: "page_authorizing", dir: dir)
    try RelaySettings.answerAuthorization()
    pumpMain(until: { settings.palette.render.caption.contains(RelaySettings.url) })
    try write(settings, language, height: 480, name: "page_updated", dir: dir)
    settings.cloudflare.accounts = [.init(id: "other", name: "Other")]
    settings.palette.render.selected = 1
    settings.palette.render.onActivate()
    try RelaySettings.answerAuthorization()
    settings.waitForFailure()
    try write(settings, language, height: 380, name: "page_account_missing", dir: dir)
  }

  private func writeChangeWhileOff(_ language: Language, dir: URL) throws {
    let settings = try makeSettings(language, isRegistered: true)
    defer { settings.stop() }
    try settings.saveRelay()
    settings.mac.access.setEnabled(false)
    settings.open()
    settings.palette.render.selected = 2
    settings.palette.render.onActivate()
    try write(settings, language, height: 400, name: "change_while_off", dir: dir)
    settings.palette.render.onActivate()
    try write(settings, language, height: 420, name: "changed_while_off", dir: dir)
  }

  private func writeLeftovers(_ language: Language, dir: URL) throws {
    let settings = try makeSettings(language)
    defer { settings.stop() }
    settings.cloudflare.faults = [
      .expose: [.refused(403, code: 10_000, message: "Authentication error")],
      .delete: Array(repeating: .refused(500), count: 3),
      .revoke: Array(repeating: .refused(500), count: 4),
    ]
    settings.open()
    settings.palette.render.onActivate()
    settings.palette.render.onActivate()
    try RelaySettings.answerAuthorization()
    for gap in [3, 10] { settings.mac.clock.passPause(TimeInterval(gap)) }
    settings.waitForFailure()
    try write(settings, language, height: 360, name: "leftover", dir: dir)
    settings.waitUntilRevocationIsGivenUp()
    try write(settings, language, height: 440, name: "not_revoked", dir: dir)
  }

  private func write(
    _ settings: RelaySettings, _ language: Language, height: CGFloat, name: String,
    width: CGFloat = 560, dir: URL
  ) throws {
    let size = NSSize(width: width, height: height)
    let variant = (width < 560 ? "_narrow" : "") + "_" + language.rawValue
    try writePNG(
      paletteSnapshot(settings.palette.render, canvas: size)
        .environment(\.localization, settings.palette.localization),
      size: size, name: "palette_settings_relay_\(name)\(variant).png", dir: dir)
  }
}

extension RelaySettings {
  fileprivate func waitForFailure() {
    pumpMain(until: { palette.render.rows.first?.failure == true }, "\(labels)")
  }

  fileprivate func waitForCode() {
    pumpMain(until: { palette.render.customBody != nil }, "\(labels)")
  }
}
