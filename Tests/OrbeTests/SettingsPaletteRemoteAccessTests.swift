import AppKit
import CoreImage
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SettingsPaletteRemoteAccessTests: OrbeTestCase {
  private(set) lazy var pushKeys = PushKeyStore(directory: TestScratch.caseDir)
  var chosenKeyFile: URL?

  func makeMac(
    makeMacKey: @escaping () throws -> MacKey = RemoteMac.makeMacKey
  ) -> RemoteMac {
    let mac = RemoteMac(makeMacKey: makeMacKey)
    addTeardownBlock { @MainActor in mac.stop() }
    return mac
  }

  private func makePalette(_ access: RemoteAccess?) -> SettingsPaletteModel {
    let settings = access.map {
      RemoteAccessSettings(
        access: $0, installer: nil, pushKeys: pushKeys,
        chooseKeyFile: { [unowned self] in chosenKeyFile })
    }
    return SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: [],
      localization: LocalizationStore(language: .ja), remoteAccess: settings)
  }

  func openList(_ mac: RemoteMac) -> SettingsPaletteModel {
    let palette = makePalette(mac.access)
    palette.openSubpalette(.remoteAccess)
    return palette
  }

  private func openRegistration(_ mac: RemoteMac) throws -> SettingsPaletteModel {
    let palette = openList(mac)
    try activate("デバイスを登録", in: palette)
    return palette
  }

  func labels(_ palette: SettingsPaletteModel) -> [String] {
    palette.render.rows.map(\.label)
  }

  func selected(_ palette: SettingsPaletteModel) -> PaletteModel.RowItem? {
    let render = palette.render
    return render.rows.indices.contains(render.selected) ? render.rows[render.selected] : nil
  }

  func activate(
    _ label: String, in palette: SettingsPaletteModel, file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    palette.render.selected = try XCTUnwrap(
      labels(palette).firstIndex(of: label), "\(labels(palette))", file: file, line: line)
    palette.render.onActivate()
  }

  func testTheRowIsInTheAppSectionAndFoundByItsNote() throws {
    XCTAssertNil(makePalette(nil).rootRowIndex(for: .subpalette(.remoteAccess)))
    let palette = makePalette(makeMac().access)
    for query in ["iPhone", "Tailscale", "Cloudflare", "接続方法", "ほかのデバイス", "通知の鍵"] {
      palette.render.query = query
      palette.render.onQueryChange()
      XCTAssertEqual(labels(palette), ["アプリ", "ほかのデバイスからの接続"], query)
    }
    palette.render.onActivate()
    XCTAssertEqual(palette.render.breadcrumb, "‹ ほかのデバイスからの接続")
    palette.render.onLeft()
    XCTAssertEqual(selected(palette)?.label, "ほかのデバイスからの接続")
  }

  func testTheAcceptanceRowTellsWhyDevicesCanOrCannotConnect() throws {
    let mac = makeMac()
    let palette = openList(mac)
    XCTAssertEqual(selected(palette)?.label, "デバイスを登録", "登録が無い間は、登録から始める")
    XCTAssertEqual(palette.render.rows.first?.detail, "デバイスを登録すると接続できます")
    try activate("接続を受け付ける  オフ", in: palette)
    XCTAssertEqual(selected(palette)?.label, "接続を受け付ける  オン")
    XCTAssertEqual(selected(palette)?.detail, "デバイスを登録すると接続できます")
    let device = try mac.register()
    let port = try XCTUnwrap(mac.port)
    XCTAssertEqual(selected(palette)?.detail, "Tailscale で待ち受け中（ポート \(port)）")
    mac.monitor.change(to: nil)
    XCTAssertEqual(selected(palette)?.detail, "Tailscale につながっていません")

    let other = try RemoteListener(address: RemoteMac.loopback, port: port, reusesAddress: true)
    other.start(from: RemoteMac.loopbackRange) { close($0) }
    mac.monitor.change(to: RemoteMac.loopback)
    XCTAssertEqual(selected(palette)?.detail, "ポート \(port) は、ほかのアプリが使用中です")
    XCTAssertEqual(selected(palette)?.failure, true)
    other.close()

    XCTAssertTrue(palette.render.onRight())
    XCTAssertEqual(selected(palette)?.detail, "登録済みのデバイスは接続できず、通知も届きません")
    let register = try XCTUnwrap(palette.render.rows.first { $0.label == "デバイスを登録" })
    XCTAssertFalse(register.enabled, "登録があるのにオフの間は選べない")
    XCTAssertEqual(register.detail, "「接続を受け付ける」をオンにすると登録できます")
    XCTAssertEqual(labels(palette).suffix(2), ["登録済みのデバイス", device.name])
  }

  // Cloudflare の無料枠は、UTC の 0 時に戻る。
  func testTheTimeOfTheLimitIsShownInTheTimeZoneOfTheMac() throws {
    let evening = Date(timeIntervalSince1970: 1_800_000_000)
    let times = [
      ("Asia/Tokyo", "午前 9 時", "9 AM"), ("Asia/Kolkata", "午前 5 時 30 分", "5:30 AM"),
      ("America/Los_Angeles", "午後 4 時", "4 PM"),
    ]
    for (name, ja, en) in times {
      let timeZone = try XCTUnwrap(TimeZone(identifier: name))
      for (language, expected) in [(Language.ja, ja), (.en, en)] {
        XCTAssertEqual(
          RemoteAccessRows.limitResetTime(language, after: evening, in: timeZone), expected)
      }
    }
  }

  func testAFailureToSaveTheSwitchIsShownUntilItIsSaved() throws {
    let palette = openList(makeMac())
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    try activate("接続を受け付ける  オフ", in: palette)
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    XCTAssertEqual(palette.render.rows.first?.failure, true)
    XCTAssertEqual(selected(palette)?.label, "接続を受け付ける  オン")
    palette.render.onActivate()
    XCTAssertEqual(labels(palette), ["接続を受け付ける  オフ", "デバイスを登録", "通知の鍵"])
  }

  func testLeavingTheRegistrationPageWithdrawsTheInfo() throws {
    let mac = makeMac()
    let palette = try openRegistration(mac)
    XCTAssertTrue(mac.access.isEnabled, "登録が無いときは、開くだけで受け付けもオンになる")
    XCTAssertEqual(labels(palette), ["登録の情報をコピー"])
    XCTAssertNotNil(palette.render.customBody)
    palette.render.onEscape()
    XCTAssertNil(mac.access.offer)
    XCTAssertEqual(selected(palette)?.label, "デバイスを登録")
    XCTAssertNil(palette.render.customBody)

    palette.render.onActivate()
    XCTAssertNotNil(mac.access.offer)
    palette.render.onScrimTap()
    XCTAssertNil(mac.access.offer, "パレットを閉じても取り消す")
    XCTAssertEqual(mac.access.status, .noDevice)
  }

  func testAnExpiredInfoIsReplacedOnRequest() throws {
    let mac = makeMac()
    let palette = try openRegistration(mac)
    let first = try XCTUnwrap(mac.access.registrationInfo)
    mac.clock.advance(by: RegistrationOffer.lifetime)
    XCTAssertEqual(labels(palette), ["新しい QR コードを表示"])
    palette.render.onActivate()
    XCTAssertEqual(labels(palette), ["登録の情報をコピー"])
    XCTAssertNotEqual(mac.access.registrationInfo?.secret, first.secret)
  }

  func testTheCopiedTextIsTheShownInfo() throws {
    let mac = makeMac()
    let palette = try openRegistration(mac)
    palette.render.onActivate()
    XCTAssertEqual(labels(palette), ["登録の情報をコピー  コピー済み"])
    let text = try XCTUnwrap(AppPasteboard.current.string(forType: .string))
    XCTAssertEqual(try RegistrationInfo(text: text), mac.access.registrationInfo)
  }

  func testADeviceIsRegisteredOnlyByChoosingItWhileItsNumberIsShown() throws {
    let mac = makeMac()
    let palette = try openRegistration(mac)
    let info = try XCTUnwrap(mac.access.registrationInfo)
    let device = RemoteDevice(name: "「登録」を選択してください")
    var proposal = try mac.propose(device, with: info)
    XCTAssertEqual(labels(palette), ["登録しない", "登録"])
    XCTAssertEqual(selected(palette)?.label, "登録しない")
    let texts = palette.render.rows.flatMap { [$0.label, $0.detail ?? ""] }
    XCTAssertFalse((texts + [palette.render.caption]).contains { $0.contains(device.name) })

    palette.render.selected = 1
    proposal.wire.teardown()
    pumpMain(until: { mac.pending?.visitor == nil }, "切断に気づかない")
    XCTAssertEqual(selected(palette)?.label, "登録", "番号は替わっていない")
    proposal = try mac.propose(device, with: info)
    XCTAssertEqual(selected(palette)?.label, "登録しない", "番号が替わっても、選択が残る")
    proposal.wire.teardown()
    pumpMain(until: { mac.pending?.visitor == nil }, "切断に気づかない")

    try activate("登録", in: palette)
    XCTAssertEqual(labels(palette), ["登録を解除", "閉じる"])
    XCTAssertEqual(selected(palette)?.label, "閉じる")
    palette.render.onActivate()
    XCTAssertEqual(palette.render.caption, "\(device.name) を登録しました")
    XCTAssertEqual(selected(palette)?.label, device.name)
    XCTAssertEqual(selected(palette)?.detail, "登録 たった今・最後の接続 なし")
    _ = try mac.signIn(proposal.device)
    XCTAssertEqual(selected(palette)?.detail, "登録 たった今・最後の接続 たった今")
  }

  func testARegistrationThatIsNotSavedTellsWhyAndCanBeTriedAgain() throws {
    let mac = makeMac()
    let palette = try openRegistration(mac)
    let info = try XCTUnwrap(mac.access.registrationInfo)
    let device = RemoteDevice()
    _ = try mac.propose(device, with: info)
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    try activate("登録", in: palette)
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    let reason = try XCTUnwrap(mac.access.offer?.saveFailure)
    let message = "設定を保存できなかったため、デバイスを登録できませんでした（\(reason)）。もう一度登録してください。"
    XCTAssertEqual(labels(palette), [message, "登録の情報をコピー"])
    XCTAssertEqual(palette.render.rows.first?.failure, true)
    XCTAssertEqual(selected(palette)?.label, "登録の情報をコピー")
    mac.monitor.change(to: nil)
    XCTAssertEqual(labels(palette), [message], "QR コードを表示できない間も、理由を残す")
    mac.monitor.change(to: RemoteMac.loopback)

    _ = try mac.propose(device, with: info)
    XCTAssertEqual(labels(palette), ["登録しない", "登録"])
    try activate("登録", in: palette)
    XCTAssertEqual(labels(palette), ["登録を解除", "閉じる"])
  }

  func testAKeyThatCannotBeMadeTellsWhyAndCanBeRetried() throws {
    var failure: CocoaError? = CocoaError(.featureUnsupported)
    let reason = try XCTUnwrap(failure).localizedDescription
    let mac = makeMac(makeMacKey: {
      if let failure { throw failure }
      return RemoteMac.makeMacKey()
    })
    let palette = try openRegistration(mac)
    XCTAssertEqual(
      labels(palette),
      [
        "接続の暗号化に使う鍵を作成できませんでした（\(reason)）。"
          + "再試行しても作成できない場合は、Mac を再起動してから、もう一度登録してください。",
        "再試行",
      ])
    XCTAssertEqual(palette.render.rows.first?.failure, true)
    XCTAssertEqual(selected(palette)?.label, "再試行")
    failure = nil
    palette.render.onActivate()
    XCTAssertEqual(labels(palette), ["登録の情報をコピー"])
  }

  func testAWrongNumberIsTurnedDownBeforeOrAfterTheRegistration() throws {
    let mac = makeMac()
    let palette = try openRegistration(mac)
    for choices in [["登録しない"], ["登録", "登録を解除"]] {
      let info = try XCTUnwrap(mac.access.registrationInfo)
      let proposal = try mac.propose(with: info)
      for choice in choices { try activate(choice, in: palette) }
      XCTAssertEqual(labels(palette), ["新しい QR コードを表示"])
      proposal.wire.waitForDisconnect()
      XCTAssertEqual(mac.access.devices.count, 0)
      palette.render.onActivate()
      XCTAssertEqual(labels(palette), ["登録の情報をコピー"])
    }
  }

  func testWithoutTailscaleTheInfoAppearsOnceItConnects() throws {
    let mac = makeMac()
    mac.monitor.change(to: nil)
    let palette = try openRegistration(mac)
    XCTAssertEqual(labels(palette), [])
    XCTAssertTrue(palette.render.customBodyFocusesCard)
    mac.monitor.change(to: RemoteMac.loopback)
    XCTAssertEqual(selected(palette)?.label, "登録の情報をコピー")
  }

  func testUnregisteringReturnsToTheListAndTellsUntilItIsSaved() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.signIn(device)
    let palette = openList(mac)
    XCTAssertEqual(selected(palette)?.label, "接続を受け付ける  オン")
    try activate(device.name, in: palette)
    XCTAssertEqual(palette.render.breadcrumb, "‹ ほかのデバイスからの接続 › iPhone")
    XCTAssertEqual(selected(palette)?.label, "登録を解除")

    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    palette.render.onActivate()
    wire.waitForDisconnect()
    XCTAssertEqual(selected(palette)?.label, "デバイスを登録")
    try activate("接続を受け付ける  オン", in: palette)
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    let reason = try XCTUnwrap(mac.access.saveError).localizedDescription
    XCTAssertEqual(
      labels(palette),
      [
        "設定を保存できませんでした（\(reason)）。次に「接続を受け付ける」かデバイスの登録を変えたときと、"
          + "Orbe を終了したときに、もう一度保存します。保存できないまま開き直すと、変更が元に戻ることがあります。",
        "接続を受け付ける  オフ", "デバイスを登録", "通知の鍵",
      ])
    XCTAssertEqual(palette.render.rows.first?.failure, true)

    palette.render.onActivate()
    XCTAssertEqual(labels(palette), ["接続を受け付ける  オン", "デバイスを登録", "通知の鍵"])
  }

  func testTheDevicePageClosesWhenTheDeviceUnregistersItself() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.signIn(device)
    _ = try mac.register(RemoteDevice(name: "iPad"))
    let palette = openList(mac)
    try activate(device.name, in: palette)
    try wire.accepts("unregister")
    XCTAssertEqual(palette.render.breadcrumb, "‹ ほかのデバイスからの接続")
    XCTAssertEqual(
      labels(palette),
      ["接続を受け付ける  オン", "デバイスを登録", "通知の鍵", "登録済みのデバイス", "iPad"])
    XCTAssertEqual(selected(palette)?.label, "iPad", "受け付けの切り替えを選ばない")
  }

  func testTheListDoesNotSelectTheSwitchWhenTheSelectedDeviceUnregistersItself() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.signIn(device)
    _ = try mac.register(RemoteDevice(name: "iPad"))
    let palette = openList(mac)
    palette.render.selected = try XCTUnwrap(labels(palette).firstIndex(of: device.name))
    try wire.accepts("unregister")
    XCTAssertEqual(selected(palette)?.label, "iPad")
  }

  func testTheCodeIsReadBackAsTheInfo() throws {
    let mac = makeMac()
    let text = try mac.offer().text()
    let code = try XCTUnwrap(RemoteRegistrationState.code(text))
    let detector = try XCTUnwrap(
      CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil))
    let found = detector.features(in: CIImage(cgImage: code)).compactMap {
      ($0 as? CIQRCodeFeature)?.messageString
    }
    XCTAssertEqual(found, [text])
    let edge = try XCTUnwrap(NSBitmapImageRep(cgImage: code).colorAt(x: 0, y: code.height / 2))
    XCTAssertEqual(edge.usingColorSpace(.deviceRGB)?.redComponent, 1, "周りの 1 マスは余白")
  }
}
