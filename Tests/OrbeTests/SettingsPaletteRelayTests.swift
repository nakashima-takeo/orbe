import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteRelayTests: OrbeTestCase {
  private lazy var pushKeys = PushKeyStore(directory: TestScratch.caseDir)

  static let permission =
    "Cloudflare のアカウント（無料で作成できます）を使用して、iPhone などのデバイスとつなぎます。"
    + "ブラウザーで、選択したアカウントのすべての Workers を作成・変更・削除でき、"
    + "そこから使用できるデータも読み書きできる許可を求めます。許可は、準備が終わると取り消します。"
    + "アカウントは 1 つだけ選択してください。"
    + "ほかの Workers やデータを置いていない、自分だけのアカウントをお勧めします。"
  static let authorizing =
    "ブラウザーで、Cloudflare の許可を待っています。"
    + "アカウントを 1 つだけ選択して許可し、この画面に戻ってください。"
  static let stuck =
    "許可した後もこの画面が進まない場合は、"
    + "Cloudflare の「接続済みアプリケーション」で Orbe の許可を取り消してください。"
  static let installed = "中継サーバーを「Example」に設置しました。"
  static let rescan = "登録したデバイスで、「Mac を追加」から読み取ってください。"
  static let withTailscale = "Tailscale を使用して登録"
  static let withoutTailscale = "Tailscale を使用せずに登録"

  func makeSettings(isOnTailnet: Bool = false) throws -> RelaySettings {
    let settings = try RelaySettings(isOnTailnet: isOnTailnet, pushKeys: pushKeys)
    addTeardownBlock { @MainActor in settings.stop() }
    return settings
  }

  func makeSettings(registeredBy route: RemoteRoute) throws -> RelaySettings {
    let settings = try makeSettings(isOnTailnet: true)
    _ = try settings.mac.register()
    if route == .relay {
      try settings.saveRelay()
      try settings.mac.access.changeRoute(to: .relay)
      settings.mac.access.closeRegistration()
    }
    settings.open()
    return settings
  }

  func testOneRowLeadsFromTheAuthorizationToTheCode() throws {
    let settings = try makeSettings()
    settings.open()
    XCTAssertEqual(settings.row("デバイスを登録")?.detail, Self.permission)
    try settings.activate("デバイスを登録")
    XCTAssertEqual(settings.labels, [Self.authorizing, "ブラウザーをもう一度開く", Self.withTailscale])
    XCTAssertEqual(settings.selected?.label, "ブラウザーをもう一度開く")
    settings.palette.render.onActivate()
    XCTAssertEqual(TestIsolation.openedExternally.count, 2)
    settings.returnToOrbe()
    XCTAssertEqual(
      settings.labels,
      [
        Self.authorizing + Self.stuck, "ブラウザーをもう一度開く", "「接続済みアプリケーション」を開く", Self.withTailscale,
      ])

    try RelaySettings.answerAuthorization()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.labels, [Self.installed, "登録の情報をコピー"])
    XCTAssertEqual(settings.selected?.label, "登録の情報をコピー")
    XCTAssertNotNil(settings.palette.render.customBody)
    XCTAssertNil(settings.mac.access.contents?.route, "設置しただけでは、接続方法を決めない")

    settings.palette.render.onEscape()
    XCTAssertEqual(settings.selected?.label, "デバイスを登録")
    XCTAssertEqual(settings.selected?.detail, "iPhone などのデバイスを、QR コードで登録します。")
    XCTAssertEqual(settings.row("中継サーバー")?.detail, "Example")
    XCTAssertFalse(settings.labels.contains { $0.hasPrefix("接続方法") })
    try settings.activate("デバイスを登録")
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.labels, ["登録の情報をコピー"], "2 回目は、設置したことを出さない")
  }

  func testAMacOnTailscaleAsksAboutTheDevice() throws {
    let settings = try makeSettings(isOnTailnet: true)
    settings.open()
    XCTAssertEqual(settings.row("デバイスを登録")?.detail, "iPhone などのデバイスを、QR コードで登録します。")
    try settings.activate("デバイスを登録")
    XCTAssertEqual(
      settings.labels,
      ["登録するデバイスでも、Tailscale を使用していますか。", "使用している", "使用していない、または分からない"])
    XCTAssertEqual(settings.selected?.label, "使用している")
    XCTAssertEqual(settings.row("使用していない、または分からない")?.detail, Self.permission)

    try settings.activate("使用していない、または分からない")
    XCTAssertEqual(settings.labels, [Self.authorizing, "ブラウザーをもう一度開く"])
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.installer.state, .idle)
    XCTAssertEqual(settings.selected?.label, "使用していない、または分からない")

    try settings.activate("使用している")
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.labels, ["登録の情報をコピー", Self.withoutTailscale])
    XCTAssertEqual(settings.row(Self.withoutTailscale)?.detail, Self.permission)
    try settings.activate(Self.withoutTailscale)
    XCTAssertEqual(settings.labels, [Self.authorizing, "ブラウザーをもう一度開く"])
    try RelaySettings.answerAuthorization()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.labels, [Self.installed, "登録の情報をコピー"])
  }

  func testTheAuthorizationNeverStartsWithoutItsExplanation() throws {
    let settings = try makeSettings(isOnTailnet: true)
    settings.open()
    settings.mac.monitor.change(to: nil)
    try settings.activate("デバイスを登録")
    XCTAssertEqual(settings.selected?.label, "使用している", "説明を出していない行から、許可の画面を開いた")
    XCTAssertEqual(TestIsolation.openedExternally.count, 0)
  }

  func testTailscaleCanBeChosenWhileWaitingForTheAuthorization() throws {
    let settings = try makeSettings()
    settings.open()
    try settings.activate("デバイスを登録")
    try settings.activate(Self.withTailscale)
    XCTAssertEqual(settings.installer.state, .idle)
    XCTAssertEqual(settings.labels, [Self.withoutTailscale])
    XCTAssertNotNil(settings.palette.render.customBody)

    XCTAssertNil(settings.selected)
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.labels, [Self.withoutTailscale], "選んでいないのに、接続方法が替わった")
    settings.mac.monitor.change(to: RemoteMac.loopback)
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.selected?.label, "登録の情報をコピー")
  }

  func testPressingEnterAgainDoesNotChangeTheRoute() throws {
    let settings = try makeSettings()
    try settings.saveRelay()
    settings.relay.refusal = .init(status: 503)
    settings.open()
    XCTAssertEqual(settings.selected?.label, "デバイスを登録")
    settings.palette.render.onActivate()
    let connecting = ["中継サーバーに接続しています。", Self.withTailscale]
    XCTAssertEqual(settings.labels, connecting)
    XCTAssertNil(settings.selected)
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.labels, connecting, "選んでいないのに、接続方法が替わった")

    settings.relay.refusal = .init(status: 429)
    settings.mac.network.change()
    pumpMain(until: { settings.labels.first?.contains("無料枠の上限") == true })
    XCTAssertNil(settings.selected)
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.labels.last, Self.withTailscale, "選んでいないのに、接続方法が替わった")

    settings.relay.refusal = nil
    settings.mac.network.change()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.selected?.label, "登録の情報をコピー")
  }

  func testTheOtherRouteIsUsedOnceItsRowIsChosen() throws {
    let settings = try makeSettings()
    try settings.saveRelay()
    settings.relay.refusal = .init(status: 503)
    settings.open()
    try settings.activate("デバイスを登録")
    settings.palette.render.onDown()
    XCTAssertEqual(settings.selected?.label, Self.withTailscale)
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.labels, [Self.withoutTailscale])

    settings.palette.render.onDown()
    XCTAssertEqual(settings.selected?.label, Self.withoutTailscale)
    settings.mac.monitor.change(to: RemoteMac.loopback)
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.selected?.label, Self.withoutTailscale, "利用者が選んだ行から、選択が移った")

    settings.palette.render.onTapRow(1)
    XCTAssertEqual(settings.labels, ["中継サーバーに接続しています。", Self.withTailscale])
    settings.palette.render.onDown()
    settings.relay.refusal = nil
    settings.mac.network.change()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.labels, ["登録の情報をコピー"])
    XCTAssertEqual(settings.selected?.label, "登録の情報をコピー")
  }

  func testAFailureTellsWhyAndCanBeTriedAgain() throws {
    let settings = try makeSettings()
    settings.open()
    try settings.activate("デバイスを登録")
    try RelaySettings.answerAuthorization(["error": "access_denied"])
    settings.wait(for: "再試行")
    XCTAssertEqual(settings.labels, ["Cloudflare の許可を得られませんでした", "再試行", Self.withTailscale])
    XCTAssertEqual(settings.palette.render.rows.first?.failure, true)
    XCTAssertEqual(settings.selected?.label, "再試行")
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.selected?.label, "ブラウザーをもう一度開く")

    settings.mac.clock.advance(by: 10 * 60)
    XCTAssertEqual(
      settings.labels,
      [
        "Cloudflare の許可を確認できませんでした。" + Self.stuck, "再試行", "「接続済みアプリケーション」を開く",
        Self.withTailscale,
      ])
    let opened = TestIsolation.openedExternally.count
    try settings.activate("「接続済みアプリケーション」を開く")
    XCTAssertEqual(TestIsolation.openedExternally.count, opened + 1)
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.labels, ["接続を受け付ける  オン", "デバイスを登録", "通知の鍵"])
  }

  func testEachFailureOfTheSetupIsToldAndTryingAgainLeadsToTheCode() throws {
    let settings = try makeSettings()
    let cloudflare = settings.cloudflare
    try settings.saveRelay()
    (cloudflare.workers, cloudflare.subdomain) = ([], nil)
    settings.relay.refusal = .init(status: 404)
    settings.open()
    try settings.activate("デバイスを登録")
    settings.wait(for: "もう一度設置")
    try settings.activate("もう一度設置")
    for step in [CloudflareFake.Call.accounts, .createSubdomain] {
      cloudflare.faults[step] = [.refused(500, code: 10_013, message: "busy")]
      try RelaySettings.answerAuthorization()
      settings.wait(for: "再試行")
      XCTAssertEqual(
        settings.labels, ["中継サーバーを設置できませんでした（10013: busy）", "再試行", Self.withTailscale])
      try settings.activate("再試行")
    }

    cloudflare.faults = [
      .expose: [.refused(500)], .delete: Array(repeating: .refused(500), count: 3),
    ]
    try RelaySettings.answerAuthorization()
    for gap in [3, 10] { settings.mac.clock.passPause(TimeInterval(gap)) }
    settings.wait(for: "再試行")
    let name = try XCTUnwrap(cloudflare.workers.first)
    XCTAssertEqual(
      settings.labels.first,
      "中継サーバーを設置できませんでした（HTTP 500）。Cloudflare の画面で、\(name) を削除してください。")

    settings.relay.refusal = nil
    try settings.activate("再試行")
    try RelaySettings.answerAuthorization()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(
      settings.labels,
      [
        "中継サーバーが Cloudflare から削除されていたため、新しく設置しました。デバイスを登録し直してください。",
        "登録の情報をコピー",
      ])
  }

  func testAFailureAfterLeavingIsShownUntilTheNextWork() throws {
    let settings = try makeSettings()
    settings.cloudflare.faults[.accounts] = [.held]
    settings.open()
    try settings.activate("デバイスを登録")
    try RelaySettings.answerAuthorization()
    pumpMain(until: { settings.cloudflare.held == 1 })
    XCTAssertEqual(settings.labels, ["中継サーバーを設置しています。"])
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.palette.render.breadcrumb, "‹ ほかのデバイスからの接続")
    settings.mac.clock.advance(by: 2 * 60)
    settings.wait(for: "Cloudflare に接続できませんでした")
    settings.palette.settleSubpalette()
    settings.open()
    XCTAssertEqual(settings.labels.first, "Cloudflare に接続できませんでした")
    XCTAssertEqual(settings.palette.render.rows.first?.failure, true)
    try settings.activate("デバイスを登録")
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.labels, ["接続を受け付ける  オン", "デバイスを登録", "通知の鍵"])
  }

  func testTheWaitForTheRelayTellsWhyItDoesNotEnd() throws {
    let settings = try makeSettings()
    try settings.saveRelay()
    settings.open()
    settings.relay.refusal = .init(status: 503)
    try settings.activate("デバイスを登録")
    XCTAssertEqual(settings.labels, ["中継サーバーに接続しています。", Self.withTailscale])
    settings.mac.clock.advance(by: 59)
    XCTAssertEqual(settings.labels.first, "中継サーバーに接続しています。")
    settings.mac.clock.advance(by: 1)
    XCTAssertEqual(
      settings.labels.first,
      "中継サーバーに接続しています。この回線から接続できない可能性があります。別の回線でお試しください。")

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
      XCTAssertEqual(settings.labels, labels + [Self.withTailscale])
      XCTAssertEqual(settings.selected?.label, "もう一度設置")
    }
    settings.relay.refusal = nil
    settings.mac.network.change()
    settings.wait(for: "登録の情報をコピー")
  }
}
