import OrbeSound
import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteSoundTests {

  func testCustomSubRows() {
    let p = model(customDone: source("a.wav", "chime.mp3"))
    drillIntoCustom(p)
    XCTAssertEqual(p.render.breadcrumb, "‹ カスタム")
    XCTAssertFalse(p.render.fieldVisible)
    XCTAssertEqual(p.render.rows.count, 3)
    XCTAssertEqual(p.render.rows[0].label, "完了の音源  chime.mp3")
    XCTAssertEqual(p.render.rows[2].label, "入力待ちも完了と同じ音  オン")
    XCTAssertTrue(p.render.rows.allSatisfy { !$0.label.hasPrefix("● ") }, "フォーム面に ● は無い")
    XCTAssertEqual(p.render.selected, 0, "入場は先頭行")
  }

  func testWaitingRowIsDisabledWhileSameAsDone() {
    let p = model(customDone: source("a.wav", "chime.mp3"))
    drillIntoCustom(p)
    XCTAssertEqual(p.render.rows[1].label, "入力待ちの音源  （完了と同じ）")
    XCTAssertFalse(p.render.rows[1].enabled)
    XCTAssertFalse(p.render.rows[1].chevron)
    p.render.onDown()
    XCTAssertEqual(p.render.selected, 2)
  }

  func testWaitingRowBecomesEditableWhenToggleOff() {
    let p = model(
      customDone: source("a.wav", "d.mp3"), customWaiting: source("b.wav", "w.mp3"),
      waitingSameAsDone: false)
    drillIntoCustom(p)
    XCTAssertEqual(p.render.rows[1].label, "入力待ちの音源  w.mp3")
    XCTAssertTrue(p.render.rows[1].enabled)
    XCTAssertEqual(p.render.rows[2].label, "入力待ちも完了と同じ音  オフ")

    let unset = model(customDone: source("a.wav", "d.mp3"), waitingSameAsDone: false)
    drillIntoCustom(unset)
    XCTAssertEqual(unset.render.rows[1].label, "入力待ちの音源  未設定")
  }

  func testToggleFlipsOnEnterAndRightArrow() {
    let p = model()
    drillIntoCustom(p)
    let changes = captureChanges(p)
    p.render.selected = 2
    p.render.onActivate()
    XCTAssertEqual(changes().map(\.id), [.notificationSoundCustomWaitingSameAsDone])
    XCTAssertEqual(changes().last?.value, .bool(false))
    XCTAssertEqual(p.render.rows[2].label, "入力待ちも完了と同じ音  オフ")
    XCTAssertEqual(p.render.selected, 2, "選択はトグル行に留まる")
    XCTAssertTrue(p.render.onRight())
    XCTAssertEqual(changes().last?.value, .bool(true), "→ も同じ反転")
  }

  func testImportWritesTheValueAndPlaysItBack() {
    let p = model(volume: 40)
    drillIntoCustom(p)
    let changes = captureChanges(p)
    let previews = capturePreviews(p)
    p.schedulePreviewEnd = { _, _ in }
    let calls = stubPicker(p, returns: URL(fileURLWithPath: "/tmp/chime.mp3"))
    p.importSoundFile = { _ in .success(self.source("new.wav", "chime.mp3", duration: 2.5)) }

    p.render.onActivate()
    XCTAssertEqual(calls(), 1)
    XCTAssertEqual(changes().map(\.id), [.notificationSoundCustomDone])
    XCTAssertEqual(p.render.rows[0].label, "完了の音源  chime.mp3", "行の表示が追従する")
    XCTAssertEqual(
      previews(), [Preview(source: .imported(file: "new.wav"), event: .done, volume: 40)],
      "取り込んだ結果を実効音量で 1 回鳴らす")
    XCTAssertEqual(p.render.rowAccessory?.row, 0, "その行に EQ が出る")
  }

  func testImportIntoTheWaitingRow() {
    let p = model(waitingSameAsDone: false)
    drillIntoCustom(p)
    let changes = captureChanges(p)
    let previews = capturePreviews(p)
    p.schedulePreviewEnd = { _, _ in }
    _ = stubPicker(p, returns: URL(fileURLWithPath: "/tmp/w.mp3"))
    p.importSoundFile = { _ in .success(self.source("w.wav", "w.mp3")) }

    p.render.selected = 1
    p.render.onActivate()
    XCTAssertEqual(changes().map(\.id), [.notificationSoundCustomWaiting])
    XCTAssertEqual(previews().last?.event, .waiting)
    XCTAssertEqual(p.render.rowAccessory?.row, 1, "その行に EQ が出る")
  }

  func testCancelledPickIsNoOp() {
    let p = model()
    drillIntoCustom(p)
    let changes = captureChanges(p)
    let previews = capturePreviews(p)
    let calls = stubPicker(p, returns: nil)
    var imported = 0
    p.importSoundFile = { _ in
      imported += 1
      return .success(self.source("x.wav", "x.mp3"))
    }

    p.render.onActivate()
    XCTAssertEqual(calls(), 1)
    XCTAssertEqual(imported, 0, "選ばれていないので取り込まない")
    XCTAssertTrue(changes().isEmpty)
    XCTAssertTrue(previews().isEmpty)
    XCTAssertEqual(p.render.rows.count, 3, "理由行は出ない")
  }

  func testCancelAfterAFailureKeepsTheSelectedRowKind() {
    let p = model()
    drillIntoCustom(p)
    _ = stubPicker(p, returns: URL(fileURLWithPath: "/tmp/broken.mp3"))
    p.importSoundFile = { _ in .failure(.unreadable) }
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.count, 4, "前提: 理由行が出ている")
    XCTAssertEqual(p.soundCustomRow(at: p.render.selected), .doneSource)

    _ = stubPicker(p, returns: nil)
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.count, 3, "理由行は消える")
    XCTAssertEqual(p.soundCustomRow(at: p.render.selected), .doneSource, "選択は完了の音源のまま")
  }

  func testImportFailureShowsANoticeAndWritesNothing() {
    for (error, expected) in [
      (SoundFileImporter.ImportError.unreadable, "読み込めない形式です（broken.mp3）"),
      (.silent, "音が入っていません（broken.mp3）"),
      (.storageFailed, "音源を保存できませんでした"),
    ] {
      let p = model()
      drillIntoCustom(p)
      let changes = captureChanges(p)
      let previews = capturePreviews(p)
      _ = stubPicker(p, returns: URL(fileURLWithPath: "/tmp/broken.mp3"))
      p.importSoundFile = { _ in .failure(error) }

      p.render.onActivate()
      XCTAssertEqual(p.render.rows.count, 4, "理由行が 1 行増える")
      XCTAssertEqual(p.render.rows[0].label, expected)
      XCTAssertFalse(p.render.rows[0].enabled)
      XCTAssertTrue(p.render.rows[0].failure, "失敗の理由なので中立な情報行の色では出さない")
      XCTAssertEqual(p.render.rows[1].label, "完了の音源  未設定", "音源行は未設定のまま")
      XCTAssertEqual(p.render.selected, 1, "選択は操作した行のまま（理由行のぶんずれる）")
      XCTAssertTrue(changes().isEmpty)
      XCTAssertTrue(previews().isEmpty, "失敗したものは鳴らさない")
    }
  }

  func testRowsKeepTheirMeaningWhileTheNoticeIsShown() {
    let p = model()
    drillIntoCustom(p)
    _ = stubPicker(p, returns: URL(fileURLWithPath: "/tmp/broken.mp3"))
    p.importSoundFile = { _ in .failure(.unreadable) }
    p.render.onActivate()
    let changes = captureChanges(p)

    p.render.selected = 3
    p.render.onActivate()
    XCTAssertEqual(changes().map(\.id), [.notificationSoundCustomWaitingSameAsDone])
    XCTAssertEqual(p.render.rows.count, 3, "次の操作で理由行は消える")
  }

  func testNoticeClearsOnLeavingTheFace() {
    let p = model()
    drillIntoCustom(p)
    _ = stubPicker(p, returns: URL(fileURLWithPath: "/tmp/broken.mp3"))
    p.importSoundFile = { _ in .failure(.unreadable) }
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.count, 4)

    p.render.onLeft()
    _ = p.render.onRight()
    XCTAssertEqual(p.render.rows.count, 3)
  }

  func testIndicatorStaysOnItsRowWhileTheNoticeComesAndGoes() {
    let p = model(waitingSameAsDone: false)
    drillIntoCustom(p)
    p.schedulePreviewEnd = { _, _ in }
    _ = stubPicker(p, returns: URL(fileURLWithPath: "/tmp/chime.mp3"))

    p.importSoundFile = { _ in .success(self.source("new.wav", "chime.mp3")) }
    p.render.onActivate()
    XCTAssertEqual(litRowLabel(p), "完了の音源  chime.mp3")
    XCTAssertEqual(p.render.rowAccessory?.row, 0)

    p.importSoundFile = { _ in .failure(.unreadable) }
    p.render.selected = 1
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.count, 4)
    XCTAssertEqual(litRowLabel(p), "完了の音源  chime.mp3", "行が下がっても鳴っている行に付いたまま")
    XCTAssertEqual(p.render.rowAccessory?.row, 1)

    p.render.selected = 3
    p.render.onActivate()
    XCTAssertEqual(p.render.rows.count, 3)
    XCTAssertEqual(litRowLabel(p), "完了の音源  chime.mp3", "行が上がっても同じ")
    XCTAssertEqual(p.render.rowAccessory?.row, 0)
  }

  private func litRowLabel(_ p: SettingsPaletteModel) -> String? {
    guard let row = p.render.rowAccessory?.row, p.render.rows.indices.contains(row) else {
      return nil
    }
    return p.render.rows[row].label
  }

  func testWorkspaceScopeWritesTheOverride() {
    var override = SettingsLayer()
    override[SettingKeys.notificationSoundCustomDone] = source("ws.wav", "ws.mp3")
    let p = model(
      customDone: source("global.wav", "global.mp3"), scope: .workspace, override: override)
    drillIntoCustom(p)
    XCTAssertEqual(p.render.rows[0].label, "完了の音源  ws.mp3", "実効値は上書き層")

    var applied: [(SettingChange, SettingsScope)] = []
    p.onApply = { applied.append(($0, $1)) }
    _ = stubPicker(p, returns: URL(fileURLWithPath: "/tmp/next.mp3"))
    p.importSoundFile = { _ in .success(self.source("next.wav", "next.mp3")) }
    p.schedulePreviewEnd = { _, _ in }
    p.render.onActivate()
    XCTAssertEqual(applied.last?.1, .workspace, "書き先は上書き層")

    p.assign(p.values.clearChange(for: .notificationSoundCustomDone))
    p.rebuild()
    XCTAssertEqual(p.render.rows[0].label, "完了の音源  global.mp3")
  }
}
