import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteRelayTests: OrbeTestCase {
  private lazy var pushKeys = PushKeyStore(directory: TestScratch.caseDir)

  static let authorizing =
    "ブラウザーで、Cloudflare の許可を待っています。"
    + "アカウントは 1 つだけ選択してください。自分だけのアカウントをお勧めします。"
  static let question = "接続方法を選んでください。後から変更できます。"
  static let copyRow = "QR コードの内容をコピー"
  static let list = ["接続を受け付ける  オン", "デバイスを登録"]

  func makeSettings(teamId: String? = nil) throws -> RelaySettings {
    let settings = try RelaySettings(pushKeys: pushKeys, teamId: teamId)
    addTeardownBlock { @MainActor in settings.stop() }
    return settings
  }

  func makeSettings(
    registeredBy route: RemoteRoute, teamId: String? = nil
  ) throws -> RelaySettings {
    let settings = try makeSettings(teamId: teamId)
    _ = try settings.mac.register()
    if route == .relay {
      try settings.saveRelay()
      try settings.mac.access.changeRoute(to: .relay)
      settings.mac.access.closeRegistration()
    }
    settings.open()
    return settings
  }

  func testTheChosenRouteLeadsFromTheAuthorizationToTheCode() throws {
    let settings = try makeSettings()
    settings.open()
    XCTAssertEqual(settings.labels, ["接続を受け付ける  オフ", "デバイスを登録"])
    XCTAssertEqual(settings.row("デバイスを登録")?.detail, "iPhone などを QR コードで登録")
    try settings.activate("デバイスを登録")
    XCTAssertEqual(settings.labels, [Self.question, "Cloudflare", "Tailscale"])
    XCTAssertEqual(settings.selected?.label, "Cloudflare")
    XCTAssertEqual(
      settings.selected?.detail, "無料のアカウントで使えます。ブラウザーでの許可は、設置が終わると取り消します。")
    XCTAssertEqual(settings.row("Tailscale")?.detail, "この Mac と登録するデバイスの両方に必要です。")
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.labels, [Self.authorizing, "ブラウザーをもう一度開く"])
    XCTAssertEqual(settings.selected?.label, "ブラウザーをもう一度開く")
    settings.palette.render.onActivate()
    XCTAssertEqual(TestIsolation.openedExternally.count, 2)

    try RelaySettings.answerAuthorization()
    settings.wait(for: Self.copyRow)
    XCTAssertEqual(settings.labels, [Self.copyRow])
    XCTAssertNotNil(settings.palette.render.customBody)
    XCTAssertNil(settings.mac.access.contents?.route, "設置しただけでは、接続方法を決めない")

    settings.palette.render.onEscape()
    XCTAssertEqual(settings.labels, [Self.question, "Cloudflare", "Tailscale"])
    XCTAssertEqual(settings.selected?.label, "Cloudflare")
    XCTAssertEqual(settings.selected?.detail, "", "設置した後も、許可の説明を出す")
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.selected?.label, "デバイスを登録")
    XCTAssertEqual(settings.labels, Self.list + ["中継サーバー"])
    XCTAssertEqual(settings.row("中継サーバー")?.detail, "Example")
  }

  func testTheContentIsCopiedOnlyOnceItsRowIsChosen() throws {
    let settings = try makeSettings()
    try settings.saveRelay()
    settings.relay.refusal = .init(status: 503)
    settings.open()
    try settings.startRegistration(by: "Cloudflare")
    XCTAssertEqual(settings.labels, ["中継サーバーに接続しています。"])
    settings.relay.refusal = nil
    settings.mac.network.change()
    settings.wait(for: Self.copyRow)
    XCTAssertNil(settings.selected)
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.labels, [Self.copyRow], "選んでいないのに、コピーした")
    settings.palette.render.onDown()
    XCTAssertEqual(settings.selected?.label, Self.copyRow)
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.selected?.label, Self.copyRow + "  コピー済み")
  }

  func testTheOtherRouteCanBeChosenUntilADeviceIsRegistered() throws {
    let settings = try makeSettings()
    settings.mac.monitor.change(to: nil)
    settings.open()
    try settings.startRegistration(by: "Cloudflare")
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.installer.state, .idle)
    XCTAssertEqual(settings.selected?.label, "Cloudflare")
    try settings.activate("Tailscale")
    XCTAssertEqual(settings.labels, [], "Tailscale につながるまで、QR コードを出さない")
    settings.mac.monitor.change(to: RemoteMac.loopback)
    settings.wait(for: Self.copyRow)
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.selected?.label, "Tailscale")
    XCTAssertEqual(TestIsolation.openedExternally.count, 1, "Tailscale を選んだのに、許可を求めた")

    _ = try settings.mac.register()
    settings.palette.render.onEscape()
    try settings.activate("デバイスを登録")
    settings.wait(for: Self.copyRow)
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.palette.render.breadcrumb, "‹ ほかのデバイスとの接続")
    XCTAssertEqual(settings.selected?.label, "デバイスを登録")
  }

  func testAnAuthorizationThatDoesNotArriveIsExplainedAfterTheUserReturns() throws {
    let settings = try makeSettings()
    settings.open()
    try settings.startRegistration(by: "Cloudflare")
    settings.returnToOrbe()
    XCTAssertEqual(settings.labels, [Self.authorizing, "ブラウザーをもう一度開く"])
    settings.mac.clock.advance(by: 60)
    XCTAssertEqual(
      settings.labels,
      [
        Self.authorizing + "許可した後もこの画面が進まない場合は、"
          + "Cloudflare の「接続済みアプリケーション」で Orbe の許可を取り消してください。",
        "ブラウザーをもう一度開く", "「接続済みアプリケーション」を開く",
      ])
    XCTAssertEqual(settings.selected?.label, "ブラウザーをもう一度開く")
  }

  func testARelayJustSetUpIsNotToldAsDeletedUntilTheWaitIsOver() throws {
    for (subdomain, limit) in [("example", 60.0), (nil, 300)] {
      let settings = try makeSettings()
      settings.cloudflare.subdomain = subdomain
      settings.relay.refusal = .init(status: 404)
      settings.open()
      try settings.startRegistration(by: "Cloudflare")
      try RelaySettings.answerAuthorization()
      func awaitMissing() {
        pumpMain(until: { settings.mac.access.status == .relay(.missing) })
      }
      awaitMissing()
      let waiting = settings.labels
      XCTAssertEqual(waiting.count, 1)
      XCTAssertEqual(waiting.first?.hasPrefix("中継サーバーに接続しています。"), true, "\(waiting)")
      settings.mac.clock.advance(by: limit - 1)
      settings.mac.network.change()
      awaitMissing()
      XCTAssertEqual(settings.labels, waiting)
      settings.mac.clock.advance(by: 1)
      settings.wait(for: "中継サーバーが見つかりません。Cloudflare の画面で削除された可能性があります。")
      settings.relay.refusal = nil
      settings.mac.network.change()
      settings.wait(for: Self.copyRow)
    }
  }

  func testAFailureTellsWhyAndCanBeTriedAgain() throws {
    let settings = try makeSettings()
    settings.open()
    try settings.startRegistration(by: "Cloudflare")
    try RelaySettings.answerAuthorization(["error": "access_denied"])
    settings.wait(for: "再試行")
    XCTAssertEqual(settings.labels, ["Cloudflare の許可を得られませんでした", "再試行"])
    XCTAssertEqual(settings.palette.render.rows.first?.failure, true)
    XCTAssertEqual(settings.selected?.label, "再試行")
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.selected?.label, "ブラウザーをもう一度開く")

    settings.mac.clock.advance(by: 10 * 60)
    XCTAssertEqual(
      settings.labels,
      [
        "Cloudflare の許可を確認できませんでした。許可した場合は、「接続済みアプリケーション」で取り消し、"
          + "Workers に覚えの無い変更が無いか確かめてください。",
        "再試行", "「接続済みアプリケーション」を開く",
      ])
    let opened = TestIsolation.openedExternally.count
    try settings.activate("「接続済みアプリケーション」を開く")
    XCTAssertEqual(TestIsolation.openedExternally.count, opened + 1)
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.labels, [Self.question, "Cloudflare", "Tailscale"])
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.labels, Self.list)
  }

  func testEachFailureOfTheSetupIsToldAndTryingAgainLeadsToTheCode() throws {
    let settings = try makeSettings()
    let cloudflare = settings.cloudflare
    try settings.saveRelay()
    (cloudflare.workers, cloudflare.subdomain) = ([], nil)
    settings.relay.refusal = .init(status: 404)
    settings.open()
    try settings.startRegistration(by: "Cloudflare")
    settings.wait(for: "もう一度設置")
    try settings.activate("もう一度設置")
    for step in [CloudflareFake.Call.accounts, .createSubdomain] {
      cloudflare.faults[step] = [.refused(500, code: 10_013, message: "busy")]
      try RelaySettings.answerAuthorization()
      settings.wait(for: "再試行")
      XCTAssertEqual(
        settings.labels, ["中継サーバーを設置できませんでした（10013: busy）", "再試行"])
      try settings.activate("再試行")
    }

    cloudflare.faults = [
      .expose: [.refused(403)], .delete: Array(repeating: .refused(500), count: 3),
    ]
    try RelaySettings.answerAuthorization()
    for gap in [3, 10] { settings.mac.clock.passPause(TimeInterval(gap)) }
    settings.wait(for: "再試行")
    let name = try XCTUnwrap(cloudflare.workers.first)
    XCTAssertEqual(
      settings.labels.first,
      "中継サーバーを設置できませんでした（HTTP 403）。Cloudflare の画面で、\(name) を削除してください。")

    settings.relay.refusal = nil
    try settings.activate("再試行")
    try RelaySettings.answerAuthorization()
    settings.wait(for: Self.copyRow)
    XCTAssertEqual(
      settings.labels,
      [
        "中継サーバーが Cloudflare から削除されていたため、新しく設置しました。デバイスを登録し直してください。",
        Self.copyRow,
      ])
  }

  func testAFailureAfterLeavingIsShownUntilTheNextWork() throws {
    let settings = try makeSettings()
    settings.cloudflare.faults[.accounts] = [.held]
    settings.open()
    try settings.startRegistration(by: "Cloudflare")
    try RelaySettings.answerAuthorization()
    pumpMain(until: { settings.cloudflare.held == 1 })
    XCTAssertEqual(settings.labels, ["中継サーバーを設置しています。"])
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.labels, [Self.question, "Cloudflare", "Tailscale"])
    settings.mac.clock.advance(by: 2 * 60)
    settings.wait(for: "Cloudflare に接続できませんでした")
    settings.palette.settleSubpalette()
    settings.open()
    XCTAssertEqual(settings.labels.first, "Cloudflare に接続できませんでした")
    XCTAssertEqual(settings.palette.render.rows.first?.failure, true)
    try settings.activate("デバイスを登録")
    XCTAssertEqual(settings.labels, [Self.question, "Cloudflare", "Tailscale"])
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.labels, Self.list)
  }

  func testTheWaitForTheRelayTellsWhyItDoesNotEnd() throws {
    let settings = try makeSettings()
    try settings.saveRelay()
    settings.open()
    settings.relay.refusal = .init(status: 503)
    try settings.startRegistration(by: "Cloudflare")
    XCTAssertEqual(settings.labels, ["中継サーバーに接続しています。"])
    settings.mac.clock.advance(by: 59)
    XCTAssertEqual(settings.labels.first, "中継サーバーに接続しています。")
    settings.mac.clock.advance(by: 1)
    XCTAssertEqual(
      settings.labels.first,
      "中継サーバーに接続しています。接続できない場合は、別の回線でお試しください。")

    let refusals: [(StandInRelay.Refusal, [String])] = [
      (
        .init(status: 404),
        ["中継サーバーが見つかりません。Cloudflare の画面で削除された可能性があります。", "もう一度設置"]
      ),
      (
        .init(status: 403, reason: "refused"),
        ["中継サーバーに拒否されました。もう一度設置してください。", "もう一度設置"]
      ),
    ]
    for (refusal, labels) in refusals {
      settings.relay.refusal = refusal
      settings.mac.network.change()
      settings.wait(for: labels[0])
      XCTAssertEqual(settings.labels, labels)
      XCTAssertEqual(settings.selected?.label, "もう一度設置")
    }
    settings.relay.refusal = nil
    settings.mac.network.change()
    settings.wait(for: Self.copyRow)
  }
}
