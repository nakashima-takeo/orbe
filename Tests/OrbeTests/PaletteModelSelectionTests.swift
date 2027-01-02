import SwiftUI
import XCTest

@testable import Orbe

// 自動で選ぶ行と、利用者が選ぶまで選ばない行。
@MainActor
final class PaletteModelSelectionTests: OrbeTestCase {
  private let status = PaletteModel.RowItem(label: "status", enabled: false)
  private let action = PaletteModel.RowItem(label: "action")
  private let other = PaletteModel.RowItem(label: "other", needsExplicitSelection: true)

  private func makeModel(
    _ rows: [PaletteModel.RowItem], selected: Int, hasBody: Bool = false
  ) -> PaletteModel {
    let model = PaletteModel()
    model.rows = rows
    if hasBody { model.customBody = AnyView(EmptyView()) }
    model.place(selected)
    model.clampSelection()
    return model
  }

  private func selectedLabel(_ model: PaletteModel) -> String? {
    guard model.rows.indices.contains(model.selected) else { return nil }
    let row = model.rows[model.selected]
    return row.enabled ? row.label : nil
  }

  func testARowThatNeedsAChoiceIsNotSelectedAutomatically() {
    for (rows, expected) in [
      ([status, other], nil), ([other], nil), ([status, action, other], "action"),
      ([other, action], "action"),
    ] {
      for selected in [-1, rows.count] {
        let model = makeModel(rows, selected: selected)
        XCTAssertEqual(selectedLabel(model), expected, "\(rows.map(\.label)) \(selected)")
      }
      let model = makeModel(rows, selected: 0)
      model.place(model.automaticSelection)
      model.clampSelection()
      XCTAssertEqual(selectedLabel(model), expected, "\(rows.map(\.label))")
    }
  }

  func testARowThatNeedsAChoiceIsReachedFromEitherSide() {
    for hasBody in [false, true] {
      for rows in [[status, other], [other]] {
        for reach: (PaletteModel) -> Void in [
          { $0.move(1) }, { $0.move(-1) }, { $0.jump(1) }, { $0.jump(-1) },
          {
            $0.inputModality = .pointer
            $0.hoverSelect(rows.count - 1)
          },
        ] {
          let model = makeModel(rows, selected: -1, hasBody: hasBody)
          XCTAssertNil(selectedLabel(model))
          reach(model)
          XCTAssertEqual(selectedLabel(model), "other")
          model.clampSelection()
          XCTAssertEqual(selectedLabel(model), "other", "選んだ行から、選択が外れた")
        }
      }
    }
  }

  func testTheUpArrowReachesTheLastRowWhenNothingIsSelected() {
    let model = makeModel([other, other, other], selected: -1)
    model.move(-1)
    XCTAssertEqual(model.selected, 2)
  }

  func testOtherRowsKeepTheNearestSelection() {
    let rows = [status, action, action, status]
    for (selected, expected) in [(-1, 1), (0, 1), (1, 1), (2, 2), (3, 1), (9, 1)] {
      XCTAssertEqual(makeModel(rows, selected: selected).selected, expected, "\(selected)")
    }
    XCTAssertEqual(makeModel([action, action], selected: 9).selected, 1)
    XCTAssertEqual(makeModel([status, status], selected: 1).selected, 1)
    XCTAssertEqual(makeModel([], selected: 3).selected, 0)
  }
}
