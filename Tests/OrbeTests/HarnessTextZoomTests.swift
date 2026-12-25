import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスの会話と入力欄の文字の倍率——範囲と刻み、app-state への書き戻しと復元、トークンの書体の解決、
/// キー操作で大きさが変わる範囲。
///
/// 壊れると何が起きるか。再起動で倍率が標準へ戻る。壊れた記録で app-state 全体が読めなくなる。範囲の外まで拡大・縮小できる。
/// 拡大した文字の太さが変わり、経過秒や行番号の桁が揺れる。開いているタブの一部だけ大きさが変わる。確認カードまで拡大され、
/// 選択肢が画面に収まらなくなる。
@MainActor
final class HarnessTextZoomTests: OrbeTestCase {
  func testAdjustStepsWithinTheRangeAndResets() {
    let zoom = HarnessTextZoom()
    XCTAssertEqual(zoom.percent, 100)
    zoom.adjust(.increase)
    XCTAssertEqual(zoom.percent, 110)
    for _ in 0..<20 { zoom.adjust(.increase) }
    XCTAssertEqual(zoom.percent, 200, "上限")
    for _ in 0..<20 { zoom.adjust(.decrease) }
    XCTAssertEqual(zoom.percent, 80, "下限")
    zoom.adjust(.reset)
    XCTAssertEqual(zoom.percent, 100)
    XCTAssertNil(AppStatePersistence.load()?.harnessTextZoom, "loaded() で作ったもの以外は書き戻さない")
  }

  func testLoadedReadsBackWhatAdjustWrote() {
    let zoom = HarnessTextZoom.loaded()
    XCTAssertEqual(zoom.percent, 100, "記録が無ければ 100%")
    zoom.adjust(.increase)
    zoom.adjust(.increase)
    XCTAssertEqual(
      AppStatePersistence.load()?.harnessTextZoom, HarnessTextZoomRecord(percent: 120))
    XCTAssertEqual(HarnessTextZoom.loaded().percent, 120)
    zoom.adjust(.reset)
    XCTAssertEqual(HarnessTextZoom.loaded().percent, 100)
  }

  func testUnreadableOrOutOfRangeRecordsFallBackWithoutLosingTheFile() throws {
    for record in [#""garbage""#, #"{"percent":"large"}"#, #"{"percent":1e40}"#] {
      try Data(#"{"preferredLanguage":"ja","harnessTextZoom":\#(record)}"#.utf8).write(
        to: appStateFile())
      XCTAssertEqual(AppStatePersistence.load()?.preferredLanguage, "ja", "他の項目は残る: \(record)")
      XCTAssertEqual(HarnessTextZoom.loaded().percent, 100, record)
    }
    for (percent, expected) in [
      (Int.min, 80), (12, 80), (104, 100), (105, 110), (900, 200), (Int.max, 200),
    ] {
      AppStatePersistence.save(
        AppStateFile(harnessTextZoom: HarnessTextZoomRecord(percent: percent)))
      XCTAssertEqual(HarnessTextZoom.loaded().percent, expected, "\(percent)")
    }
  }

  func testMetricsKeepTheFaceOfTheToken() {
    let faces: [(CGFloat) -> NSFont] = [
      { .systemFont(ofSize: $0, weight: .regular) },
      { .systemFont(ofSize: $0, weight: .semibold) },
      { .monospacedSystemFont(ofSize: $0, weight: .regular) },
      { .monospacedDigitSystemFont(ofSize: $0, weight: .medium) },
    ]
    for (percent, size) in [(100, CGFloat(10)), (140, 14)] {
      for face in faces {
        XCTAssertEqual(
          HarnessTextMetrics(percent: percent).nsFont(face(10)), face(size),
          "その大きさで直接作った書体と同じ")
      }
    }
    let digits = HarnessTextMetrics(percent: 130).nsFont(
      .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
    let widths = Set(
      "0123456789".map {
        (String($0) as NSString).size(withAttributes: [.font: digits]).width
      })
    XCTAssertEqual(widths.count, 1, "数字の幅が揃う")
  }
}
