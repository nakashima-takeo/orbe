import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SettingsPaletteRemoteAccessTests {
  private var now: RemoteTimestamp { RemoteTimestamp(RemoteMac.date) }

  private func keyRow(_ palette: SettingsPaletteModel) -> PaletteModel.RowItem? {
    palette.render.rows.first { $0.label == "iPhone への通知" }
  }

  func testTheKeyIsImportedReplacedAndDeletedOnItsPage() throws {
    let mac = makeMac()
    let palette = openList(mac, teamId: PushFixture.teamId)
    XCTAssertNil(keyRow(palette), "登録も鍵も無い間は出さない")
    _ = try mac.register()
    XCTAssertEqual(keyRow(palette)?.detail, "未設定")
    try activate("iPhone への通知", in: palette)
    XCTAssertEqual(palette.render.breadcrumb, "‹ ほかのデバイスとの接続 › iPhone への通知")
    XCTAssertEqual(labels(palette), ["鍵のファイルを選択"])
    palette.render.onActivate()
    XCTAssertEqual(labels(palette), ["鍵のファイルを選択"], "選ばずに閉じただけで、画面が変わった")

    chosenKeyFile = try PushKeyTests.keyFile()
    palette.render.onActivate()
    XCTAssertEqual(labels(palette), ["鍵のファイルを選択", "鍵を削除"])
    XCTAssertEqual(selected(palette)?.detail, "鍵の ID: AB12CD34EF")

    chosenKeyFile = try PushKeyTests.keyFile("key.p8")
    palette.render.onActivate()
    XCTAssertEqual(palette.render.rows.first?.failure, true)
    XCTAssertTrue(labels(palette)[0].hasPrefix("ファイル名から鍵の ID を読み取れません"), labels(palette)[0])
    XCTAssertEqual(selected(palette)?.detail, "鍵の ID: AB12CD34EF", "使えないファイルで、今の鍵を失った")
    let broken = TestScratch.caseDir.appendingPathComponent("AuthKey_XX12CD34EF.p8")
    try Data("x".utf8).write(to: broken)
    chosenKeyFile = broken
    palette.render.onActivate()
    XCTAssertEqual(labels(palette).first, "このファイルは、鍵として読み取れません")

    chosenKeyFile = try PushKeyTests.keyFile("AuthKey_ZZ99ZZ99ZZ.p8")
    palette.render.onActivate()
    XCTAssertEqual(labels(palette), ["鍵のファイルを選択", "鍵を削除"], "前の失敗が残った")
    palette.render.onLeft()
    XCTAssertEqual(selected(palette)?.label, "iPhone への通知")
    XCTAssertEqual(selected(palette)?.detail, "設定済み")
    mac.access.remove(mac.access.devices[0].deviceKey)
    XCTAssertEqual(selected(palette)?.label, "iPhone への通知", "登録を解除しても、鍵を削除できる")

    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    palette.render.onActivate()
    XCTAssertTrue(labels(palette)[0].hasPrefix("設定を保存できませんでした"), labels(palette)[0])
    try activate("鍵を削除", in: palette)
    XCTAssertTrue(labels(palette)[0].hasPrefix("鍵を削除できませんでした"), labels(palette)[0])
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    XCTAssertEqual(pushKeys.key?.id, "ZZ99ZZ99ZZ", "失敗したのに、鍵を失った")
    try activate("鍵を削除", in: palette)
    XCTAssertNil(pushKeys.key)
    XCTAssertEqual(labels(palette), ["鍵のファイルを選択"])
    XCTAssertEqual(selected(palette)?.label, "鍵のファイルを選択")
    palette.render.onLeft()
    XCTAssertEqual(selected(palette)?.label, "デバイスを登録", "受け付けの切り替えを選ばない")
  }

  func testNothingAboutPushesIsShownWithoutATeam() throws {
    let mac = makeMac()
    let device = try mac.register()
    try mac.signIn(device).accepts("register_push", device.pushDestination())
    try pushKeys.importKey(from: PushKeyTests.keyFile())
    mac.access.updatePush(of: device.publicKey) {
      $0.failure = .init(reason: "TooManyRequests", at: now)
    }
    let palette = openList(mac)
    XCTAssertEqual(
      labels(palette), ["接続を受け付ける  オン", "デバイスを登録", "登録済みのデバイス", device.name])
    XCTAssertNil(palette.render.rows.last?.leading, "この版では直せない失敗の印を出した")
    try activate(device.name, in: palette)
    XCTAssertEqual(labels(palette), ["登録を解除"])

    for (teamId, isFound) in [(nil, false), (PushFixture.teamId, true)] {
      let palette = openList(mac, teamId: teamId)
      palette.render.onLeft()
      palette.render.query = "iPhone への通知"
      palette.render.onQueryChange()
      XCTAssertEqual(labels(palette).contains("ほかのデバイスとの接続"), isFound)
    }
  }

  func testAKeyRejectedByAppleIsShownWithTheReason() throws {
    let reasons = [
      "InvalidProviderToken": "鍵が無効か、アプリとは別のチームの鍵です",
      "BadEnvironmentKeyIdInToken": "鍵の環境（開発用・本番用）が、アプリと合っていません",
      "TopicDisallowed": "この鍵では Orbe のアプリに送れません",
      "Forbidden": "この鍵では Orbe のアプリに送れません",
      "ExpiredProviderToken":
        "Mac の時刻がずれています。時刻を直してからデバイスで Orbe のアプリを開くと、送信を再開します。",
      "MissingProviderToken": "MissingProviderToken",
    ]
    let mac = makeMac()
    let device = try mac.register()
    try mac.signIn(device).accepts("register_push", device.pushDestination())
    try pushKeys.importKey(from: PushKeyTests.keyFile())
    let palette = openList(mac, teamId: PushFixture.teamId)
    for (reason, text) in reasons {
      mac.access.updatePush(of: device.publicKey) {
        $0.failure = .init(reason: reason, isKeyRejected: true, at: now)
      }
      XCTAssertEqual(keyRow(palette)?.detail, "Apple に拒否されました: \(text)")
      XCTAssertEqual(keyRow(palette)?.failure, true)
      XCTAssertNil(palette.render.rows.last?.leading, "鍵の問題を、デバイスの問題とも示した")
    }
    try activate("iPhone への通知", in: palette)
    XCTAssertEqual(palette.render.rows.first?.label.hasPrefix("Apple に拒否されました"), true)
    mac.access.updatePush(of: device.publicKey) { $0.failure = nil }
    XCTAssertEqual(labels(palette), ["鍵のファイルを選択", "鍵を削除"])
  }

  func testTheDevicePageTellsWhetherNotificationsArrive() throws {
    let mac = makeMac()
    let device = try mac.register()
    let palette = openList(mac, teamId: PushFixture.teamId)
    try activate(device.name, in: palette)
    let status = { palette.render.rows.first { $0.label == "通知" } }
    XCTAssertEqual(status()?.enabled, false)
    XCTAssertEqual(status()?.detail, "宛先が未登録です。デバイスで Orbe のアプリを開き、通知を許可してください。")
    XCTAssertEqual(status()?.failure, false)

    try mac.signIn(device).accepts("register_push", device.pushDestination())
    XCTAssertEqual(status()?.detail, "まだ通知はありません")
    mac.access.updatePush(of: device.publicKey) { $0.lastSentAt = now }
    XCTAssertEqual(status()?.detail, "最後の通知 たった今")
    XCTAssertEqual(status()?.failure, false)

    mac.access.updatePush(of: device.publicKey) {
      $0.failure = .init(reason: "TooManyRequests", at: now)
    }
    XCTAssertEqual(status()?.detail, "送れませんでした（たった今）: TooManyRequests")
    XCTAssertEqual(status()?.failure, true)
    mac.access.updatePush(of: device.publicKey) {
      $0.destination = nil
      $0.failure = .init(reason: "Unregistered", at: now)
    }
    XCTAssertEqual(
      status()?.detail, "宛先が無効になりました。デバイスで Orbe のアプリを開くと、登録し直されます。")
    XCTAssertEqual(status()?.failure, true)
    palette.render.onLeft()
    XCTAssertNotNil(selected(palette)?.leading, "一覧に、警告の印が無い")
  }
}
