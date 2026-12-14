import SwiftUI
import XCTest

@testable import Orbe

/// ホバー選択追従と入力モダリティ・ガード、および `rows`＋`customBody` 併存時の端到達スクロール要求を検証する。
/// ガードは「選択を置いた側が意図を持っている間は実マウス移動があるまでホバーに奪わせない」で、`selected` への
/// 代入経路が増えても効き続ける必要がある。併存面では先頭・末尾有効行からラップせず上端バナー・下端カードへ到達させる。
@MainActor
final class PaletteModelHoverTests: OrbeTestCase {
  private func model() -> PaletteModel {
    let m = PaletteModel()
    m.rows = (0..<5).map { PaletteModel.RowItem(label: "row\($0)") }
    return m
  }

  /// 初期は `.keyboard`。開いた直後にカーソルがカード上にあってもホバーが初期選択を奪わない。
  func testHoverIsSuppressedBeforeAnyPointerMove() {
    let m = model()
    m.selected = 2
    m.hoverSelect(4)
    XCTAssertEqual(m.selected, 2)
  }

  /// ホバー追従はモダリティを維持し、続くホバーも効き続ける。
  func testHoverKeepsPointerModality() {
    let m = model()
    m.inputModality = .pointer
    m.hoverSelect(1)
    m.hoverSelect(3)
    XCTAssertEqual(m.selected, 3)
  }

  /// キー移動は `.keyboard` へ戻す。スクロールで行がカーソル下へ来ても選択を奪われない。
  func testKeyMoveRestoresKeyboardModality() {
    let m = model()
    m.inputModality = .pointer
    m.move(1)
    m.hoverSelect(4)
    XCTAssertEqual(m.selected, 1)
  }

  /// ホバー以外の代入（絞り込みでの先頭リセット・ドリルイン等、パレットモデルが直接置く経路）も
  /// `.keyboard` へ戻す。矢印移動だけを守ると、打鍵で行が入れ替わった瞬間に奪取が漏れる。
  func testModelDrivenSelectionRestoresKeyboardModality() {
    let m = model()
    m.inputModality = .pointer
    m.selected = 0  // 行集合の入れ替え時にパレットモデルが置く選択
    m.hoverSelect(4)
    XCTAssertEqual(m.selected, 0)
  }

  /// `rows`＋`customBody` 併存時は先頭／末尾有効行でラップせず端到達スクロール要求を出し、
  /// `jump` も両端到達要求を発火する（対: `customBody == nil` では従来どおりラップし要求しない）。
  func testCombinedCustomBodyMoveAndJumpRequestScrollEdgesWithoutWrapping() {
    let m = PaletteModel()
    m.rows = [
      .init(label: "banner", enabled: false, failure: true),
      .init(label: "action-1", enabled: true),
      .init(label: "action-2", enabled: true),
    ]
    m.customBody = AnyView(EmptyView())
    m.place(1)

    m.move(-1)
    XCTAssertEqual(m.selected, 1, "先頭有効行からの ↑ はラップしない")
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)

    m.move(1)
    XCTAssertEqual(m.selected, 2, "通常移動で端要求をクリアする")
    XCTAssertNil(m.scrollEdgeRequest)

    m.move(1)
    XCTAssertEqual(m.selected, 2, "末尾有効行からの 1 回目 ↓ は customBodyTop へ進む")
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .customBodyTop)

    m.move(1)
    XCTAssertEqual(m.selected, 2, "customBodyTop からの 2 回目 ↓ は bottom へ進む")
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    let firstBottomToken = m.scrollEdgeRequest?.token
    m.move(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    XCTAssertNotEqual(m.scrollEdgeRequest?.token, firstBottomToken, "再度の端押しでトークン更新")

    m.move(-1)
    XCTAssertEqual(m.selected, 2, "bottom からの ↑ は selected を維持して customBodyTop へ戻す")
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .customBodyTop)

    m.move(-1)
    XCTAssertEqual(m.selected, 2, "customBodyTop からの ↑ は端要求をクリアして末尾有効行へ戻す")
    XCTAssertNil(m.scrollEdgeRequest)

    m.jump(-1)
    XCTAssertEqual(m.selected, 1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)
    m.jump(1)
    XCTAssertEqual(m.selected, 2)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)

    // 対の検証: customBody == nil では端でラップし scrollEdgeRequest を発火しない。
    let plain = PaletteModel()
    plain.rows = m.rows
    plain.place(1)
    plain.move(-1)
    XCTAssertEqual(plain.selected, 2, "通常リストは先頭から ↑ で末尾へラップする")
    XCTAssertNil(plain.scrollEdgeRequest)
  }
}
