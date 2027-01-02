import OrbeTestSupport
import XCTest

@testable import Orbe

extension SettingsPaletteRelayTests {
  private static let replaced =
    "中継サーバーが Cloudflare から削除されていたため、新しく設置しました。デバイスを登録し直してください。"
  private static let scanLater =
    "「接続を受け付ける」をオンにし、「デバイスを登録」の QR コードを、登録済みのデバイスで読み取ってください。"

  // 許可を受け取り、Cloudflare とのやり取りを始めた所まで進める。
  private func startWork(_ row: String, in settings: RelaySettings) throws {
    try settings.activate("中継サーバー")
    try settings.activate(row)
    try RelaySettings.answerAuthorization()
    pumpMain(until: { settings.installer.state.isWorking })
  }

  func testAResultIsKeptUntilAPageCanShowIt() throws {
    let settings = try makeSettings(registeredBy: .relay, teamId: PushFixture.teamId)
    settings.cloudflare.workers = []
    try startWork("もう一度設置", in: settings)
    settings.palette.render.onEscape()
    try settings.activate("iPhone への通知")
    pumpMain(until: { !settings.installer.state.isRunning })
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.palette.render.caption, Self.replaced)
    XCTAssertEqual(settings.installer.state, .idle)
  }

  func testAFailureIsKeptUntilAPageCanShowIt() throws {
    let settings = try makeSettings(registeredBy: .tailscale, teamId: PushFixture.teamId)
    try settings.saveRelay()
    settings.cloudflare.faults[.accounts] = [.refused(403)]
    try startWork("もう一度設置", in: settings)
    settings.palette.render.onEscape()
    try settings.activate("iPhone への通知")
    pumpMain(until: { !settings.installer.state.isRunning })
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.labels.first, "中継サーバーを設置できませんでした（HTTP 403）")
  }

  func testTheRouteDoesNotBecomeTheRelayWhileItIsReplacedOrDeleted() throws {
    for row in ["もう一度設置", "削除"] {
      let settings = try makeSettings(registeredBy: .tailscale)
      try settings.saveRelay()
      settings.cloudflare.faults[.accounts] = [.held]
      try startWork(row, in: settings)
      pumpMain(until: { settings.cloudflare.held == 1 })
      settings.palette.render.onEscape()
      try settings.activate("接続方法  Tailscale")
      try settings.activate("変更")
      XCTAssertEqual(settings.palette.render.breadcrumb, "‹ ほかのデバイスとの接続 › 中継サーバー", row)
      XCTAssertEqual(settings.mac.access.route, .tailscale, row)

      // 失敗が残っていても、接続方法を変えれば QR コードへ進む。
      settings.palette.render.onEscape()
      settings.mac.clock.advance(by: 2 * 60)
      pumpMain(until: { !settings.installer.state.isRunning })
      try settings.activate("接続方法  Tailscale")
      try settings.activate("変更")
      settings.wait(for: Self.copyRow)
      XCTAssertEqual(settings.mac.access.route, .relay, row)
    }
  }

  func testTheRelayIsDeletedToTheEndAfterTheSettingsAreClosed() throws {
    let settings = try makeSettings(registeredBy: .relay)
    try startWork("削除", in: settings)
    settings.palette.settleSubpalette()
    pumpMain(until: { !settings.installer.state.isRunning })
    XCTAssertNil(settings.mac.access.relay)
    settings.open()
    XCTAssertEqual(settings.palette.render.caption, "中継サーバーを削除しました。")
    XCTAssertEqual(settings.labels, Self.list + ["接続方法  Cloudflare"])
  }

  func testADeviceIsNotRegisteredThroughTheRelayBeingDeleted() throws {
    let settings = try makeSettings(registeredBy: .relay)
    try startWork("削除", in: settings)
    settings.palette.render.onEscape()
    try settings.activate("デバイスを登録")
    XCTAssertEqual(settings.palette.render.breadcrumb, "‹ ほかのデバイスとの接続 › 中継サーバー")
    XCTAssertNil(settings.mac.access.registration)
    settings.wait(for: "デバイスを登録")
    XCTAssertEqual(settings.palette.render.caption, "中継サーバーを削除しました。")
    XCTAssertNil(settings.mac.access.relay)
  }

  func testWhileOffTheCodeIsPromisedForLater() throws {
    let settings = try makeSettings(registeredBy: .tailscale)
    try settings.saveRelay()
    settings.mac.access.setEnabled(false)
    try settings.activate("接続方法  Tailscale")
    XCTAssertEqual(
      settings.labels.first,
      "Cloudflare での接続に変更します。" + Self.scanLater)
    try settings.activate("変更")
    XCTAssertEqual(
      settings.palette.render.caption, "接続方法を変更しました。" + Self.scanLater)
    XCTAssertEqual(settings.mac.access.route, .relay)

    settings.cloudflare.subdomain = "renamed"
    try startWork("もう一度設置", in: settings)
    settings.wait(for: "削除")
    XCTAssertEqual(
      settings.palette.render.caption.components(separatedBy: "\n").first,
      "中継サーバーの URL が変わりました。" + Self.scanLater)
    XCTAssertFalse(settings.mac.access.isEnabled, "受け付けをオンに戻した")
  }

  func testTheSelectionDoesNotMoveToTheSwitchWhenTheRelayIsDeleted() throws {
    let settings = try makeSettings(registeredBy: .tailscale)
    try settings.saveRelay()
    for (isEnabled, selected) in [(true, "デバイスを登録"), (false, "接続方法  Tailscale")] {
      settings.mac.access.setEnabled(isEnabled)
      try startWork("削除", in: settings)
      settings.palette.render.onEscape()
      XCTAssertEqual(settings.selected?.label, "中継サーバー")
      pumpMain(until: { !settings.installer.state.isRunning })
      XCTAssertEqual(settings.selected?.label, selected)
      try settings.saveRelay()
    }
  }

  func testTheCodeOfAnotherRelayIsNotMarkedAsCopied() throws {
    let settings = try makeSettings()
    try settings.saveRelay()
    settings.open()
    try settings.startRegistration(by: "Cloudflare")
    settings.wait(for: Self.copyRow)
    try settings.activate(Self.copyRow)
    XCTAssertEqual(settings.labels, [Self.copyRow + "  コピー済み"])
    settings.relay.refusal = .init(status: 403, reason: "refused")
    settings.mac.network.change()
    settings.wait(for: "もう一度設置")
    settings.relay.refusal = nil
    try settings.activate("もう一度設置")
    try RelaySettings.answerAuthorization()
    settings.wait(for: Self.copyRow)
  }
}

extension RelayInstaller.State {
  fileprivate var isWorking: Bool { if case .running(_, .working) = self { true } else { false } }
}
