import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SettingsPaletteRelayTests {
  private static let rescan = "登録したデバイスで、「Mac を追加」から読み取ってください。"

  private static func caption(news: String = "") -> String {
    "Example\n\(RelaySettings.url)\n\(news)変更には、ブラウザーでの許可が必要です。"
  }

  func testAMissingRelayIsReplacedWithOneAuthorization() throws {
    let settings = try makeSettings(registeredBy: .relay)
    settings.cloudflare.workers = []
    settings.relay.refusal = .init(status: 404)
    settings.mac.network.change()
    pumpMain(until: { settings.mac.access.status == .relay(.missing) })
    try settings.activate("中継サーバー")
    XCTAssertEqual(
      settings.selected?.detail, "新しい中継サーバーを設置します。デバイスの登録もすべて削除されます。")
    settings.palette.render.onActivate()
    XCTAssertEqual(
      settings.labels.first, "ブラウザーで、Cloudflare の許可を待っています。「Example」だけを選択してください。")
    settings.relay.refusal = nil
    try RelaySettings.answerAuthorization()
    settings.wait(for: Self.copyRow)
    XCTAssertEqual(
      settings.labels,
      [
        "中継サーバーが Cloudflare から削除されていたため、新しく設置しました。デバイスを登録し直してください。",
        Self.copyRow,
      ])
    XCTAssertEqual(settings.mac.access.devices.count, 0)
    settings.palette.render.onEscape()
    try settings.activate("中継サーバー")
    XCTAssertEqual(settings.labels, ["もう一度設置", "削除"])
  }

  func testAMissingRelayIsToldWhereItIsSetUpAgain() throws {
    let settings = try makeSettings(registeredBy: .relay)
    try settings.saveRelay(programHash: Data([1]))
    settings.relay.refusal = .init(status: 404)
    settings.mac.network.change()
    pumpMain(until: { settings.mac.access.status == .relay(.missing) })
    XCTAssertEqual(settings.row("中継サーバー")?.detail, "Example")
    let route = settings.row("接続方法  Cloudflare")
    XCTAssertEqual(route?.detail, "中継サーバーが見つかりません。「中継サーバー」から、もう一度設置してください。")
    XCTAssertEqual(route?.failure, true)
    try settings.activate("中継サーバー")
    XCTAssertEqual(
      settings.labels,
      ["中継サーバーが見つかりません。Cloudflare の画面で削除された可能性があります。", "もう一度設置", "削除"])
    XCTAssertEqual(settings.palette.render.rows.first?.failure, true)
    XCTAssertEqual(settings.selected?.label, "もう一度設置")
    XCTAssertEqual(settings.palette.render.caption, Self.caption())

    settings.relay.refusal = nil
    settings.mac.network.change()
    pumpMain(until: { settings.labels == ["もう一度設置", "削除"] }, "\(settings.labels)")
    XCTAssertEqual(settings.selected?.label, "もう一度設置")
    XCTAssertEqual(
      settings.palette.render.caption, Self.caption(news: "新しいプログラムがあります\n"))
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.row("中継サーバー")?.detail, "Example・新しいプログラムがあります")
  }

  func testTheRelayIsUpdatedMovedAndDeletedFromItsPage() throws {
    let settings = try makeSettings(registeredBy: .relay)
    try settings.saveRelay(programHash: Data([1]))
    XCTAssertEqual(settings.row("中継サーバー")?.detail, "Example・新しいプログラムがあります")
    try settings.activate("中継サーバー")
    XCTAssertEqual(settings.labels, ["もう一度設置", "削除"])
    XCTAssertEqual(settings.selected?.label, "もう一度設置")
    pumpMain(until: { settings.mac.access.status == .relay(.waiting) })
    XCTAssertEqual(
      settings.selected?.detail, "この版の Orbe のプログラムに置き換えます。登録はそのまま使えます。")
    XCTAssertEqual(settings.row("削除")?.detail, "デバイスの登録もすべて削除されます。")
    XCTAssertEqual(
      settings.palette.render.caption, Self.caption(news: "新しいプログラムがあります\n"))

    settings.palette.render.onActivate()
    XCTAssertEqual(settings.selected?.label, "ブラウザーをもう一度開く")
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.selected?.label, "もう一度設置", "許可の受け取りをやめて、中継の画面に残る")
    settings.palette.render.onActivate()
    try RelaySettings.answerAuthorization()
    settings.wait(for: "削除")
    XCTAssertEqual(
      settings.palette.render.caption,
      "中継サーバーのプログラムを置き換えました。\n" + Self.caption())

    settings.cloudflare.subdomain = "renamed"
    try settings.activate("もう一度設置")
    try RelaySettings.answerAuthorization()
    settings.wait(for: Self.copyRow)
    XCTAssertEqual(
      settings.labels,
      ["中継サーバーの URL が変わりました。" + Self.rescan, Self.copyRow])
    XCTAssertEqual(
      settings.mac.access.registrationInfo?.endpoint.text,
      "https://orbe-relay-0123456789abcdef.renamed.workers.dev")
    XCTAssertEqual(settings.mac.access.devices.count, 1)
    settings.palette.render.onEscape()

    try settings.activate("中継サーバー")
    try settings.activate("削除")
    try RelaySettings.answerAuthorization()
    settings.wait(for: "デバイスを登録")
    XCTAssertEqual(settings.palette.render.caption, "中継サーバーを削除しました。")
    XCTAssertEqual(
      settings.labels, Self.list + ["接続方法  Cloudflare"])
  }

  func testOnlyTheInfoOnThisMacIsDeletedWhenTheAccountIsLost() throws {
    let settings = try makeSettings(registeredBy: .relay)
    settings.cloudflare.accounts = [.init(id: "other", name: "Other")]
    try settings.activate("中継サーバー")
    try settings.activate("削除")
    try RelaySettings.answerAuthorization()
    settings.wait(for: "再試行")
    XCTAssertEqual(
      settings.labels,
      [
        "「Example」が許可されなかったため、変更しませんでした。許可の画面で、このアカウントを選択してください。",
        "再試行", "この Mac の情報だけを削除",
      ])
    XCTAssertEqual(
      settings.row("この Mac の情報だけを削除")?.detail,
      "中継サーバーは残るので、Cloudflare の画面で削除してください。デバイスの登録もすべて削除されます。")
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.selected?.label, "削除")
    settings.palette.render.onActivate()
    try RelaySettings.answerAuthorization()
    settings.wait(for: "再試行")
    try settings.activate("この Mac の情報だけを削除")
    XCTAssertNil(settings.mac.access.relay)
    XCTAssertEqual(settings.mac.access.devices.count, 0)
    XCTAssertEqual(
      settings.labels, Self.list + ["接続方法  Cloudflare"])
  }

  func testChangingTheRouteKeepsTheDevicesAndShowsTheCode() throws {
    let settings = try makeSettings(registeredBy: .tailscale)
    let port = try XCTUnwrap(settings.mac.port)
    XCTAssertNil(settings.row("接続を受け付ける  オン")?.detail, "状態を 2 つの行に出す")
    XCTAssertEqual(
      settings.row("接続方法  Tailscale")?.detail, "Tailscale で待ち受け中（ポート \(port)）")
    try settings.activate("接続方法  Tailscale")
    XCTAssertEqual(
      settings.labels,
      [
        "Cloudflare での接続に変更します。変更した後の QR コードを、登録済みのデバイスで読み取ってください。",
        "変更", "キャンセル",
      ])
    XCTAssertEqual(settings.selected?.detail, "ブラウザーで Cloudflare の許可が必要です。")
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.labels, [Self.authorizing, "ブラウザーをもう一度開く"])
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.selected?.label, "変更")
    XCTAssertEqual(settings.mac.access.contents?.route, .tailscale)

    settings.palette.render.onActivate()
    try RelaySettings.answerAuthorization()
    settings.wait(for: Self.copyRow)
    XCTAssertEqual(settings.labels, [Self.rescan, Self.copyRow])
    XCTAssertEqual(settings.mac.access.contents?.route, .relay)
    XCTAssertEqual(settings.mac.access.devices.count, 1)

    settings.palette.render.onEscape()
    try settings.activate("接続方法  Cloudflare")
    XCTAssertEqual(
      settings.labels.first,
      "Tailscale での接続に変更します。変更した後の QR コードを、登録済みのデバイスで読み取ってください。")
    XCTAssertEqual(settings.selected?.detail, "")
    settings.palette.render.onActivate()
    settings.wait(for: Self.copyRow)
    XCTAssertEqual(settings.labels, [Self.rescan, Self.copyRow])
    XCTAssertEqual(settings.mac.access.contents?.route, .tailscale)
  }

  func testWithoutDevicesTheRouteChangesInPlace() throws {
    let settings = try makeSettings(registeredBy: .tailscale)
    settings.mac.access.remove(settings.mac.access.devices[0].deviceKey)
    try settings.activate("接続方法  Tailscale")
    XCTAssertEqual(settings.selected?.label, "接続方法  Cloudflare")
    XCTAssertEqual(TestIsolation.openedExternally.count, 0)
  }

  func testARouteThatIsNotSavedStays() throws {
    let settings = try makeSettings(registeredBy: .relay)
    try settings.activate("接続方法  Cloudflare")
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    settings.palette.render.onActivate()
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    XCTAssertEqual(settings.palette.render.rows.first?.failure, true)
    XCTAssertEqual(settings.selected?.label, "変更")
    XCTAssertEqual(settings.mac.access.contents?.route, .relay)
  }

  func testAnAuthorizationThatRemainsIsToldOnEveryPage() throws {
    let settings = try makeSettings()
    settings.cloudflare.faults[.revoke] = Array(repeating: .refused(500), count: 4)
    settings.open()
    try settings.startRegistration(by: "Cloudflare")
    try RelaySettings.answerAuthorization()
    settings.wait(for: Self.copyRow)
    settings.waitUntilRevocationIsGivenUp()
    let notRevoked =
      "Cloudflare の許可を取り消せませんでした。"
      + "「接続済みアプリケーション」で取り消すか、1 時間で切れるまでお待ちください。"
    XCTAssertEqual(
      settings.labels,
      [notRevoked, "「接続済みアプリケーション」を開く", Self.copyRow])
    settings.palette.render.onEscape()
    settings.palette.render.onEscape()
    XCTAssertEqual(Array(settings.labels.prefix(2)), [notRevoked, "「接続済みアプリケーション」を開く"])
    XCTAssertEqual(settings.selected?.label, "デバイスを登録")
  }

  func testADeviceThatKeepsFailingIsMarked() throws {
    let settings = try makeSettings(registeredBy: .tailscale)
    let device = settings.mac.access.devices[0]
    let peers = settings.mac.access.expectedPeers
    while !settings.mac.access.hasRepeatedFailures(device) {
      _ = peers.record(.mismatched, of: device.linkSecret.registrationId)
    }
    settings.mac.access.notify()
    XCTAssertEqual(settings.row(device.name)?.detail, "接続の失敗が続いています")
    XCTAssertEqual(settings.row(device.name)?.failure, true)
  }
}
