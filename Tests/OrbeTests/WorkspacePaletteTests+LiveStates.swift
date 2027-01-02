import XCTest

@testable import Orbe

extension WorkspacePaletteTests {

  private func liveItems() -> [WorkspacePaletteModel.Item] {
    [
      WorkspacePaletteModel.Item(
        id: Self.ids[0], name: "api", isActive: true, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false)),
      WorkspacePaletteModel.Item(
        id: Self.ids[2], name: "api-infra", isActive: false, dir: "/", canSetDir: true,
        canClose: true,
        live: .init(rollup: [(state: "dormant", count: 2)], dormant: true)),
      WorkspacePaletteModel.Item(
        id: Self.ids[1], name: "docs", isActive: false, dir: "/", canSetDir: true, canClose: true,
        live: .init(rollup: [], dormant: false)),
    ]
  }

  func testUpdateLiveStatesRefreshesChipsWithoutDisturbingFilterSelectionOrFocus() {
    let p = palette()
    p.setItems(liveItems())
    type(p, "api")
    send(p, down)
    let token = p.render.focusToken
    let rowCount = p.render.rows.count

    p.updateLiveStates([
      Self.ids[0]: .init(rollup: [], dormant: false),
      Self.ids[1]: .init(rollup: [], dormant: false),
      Self.ids[2]: .init(
        rollup: [(state: "working", count: 1), (state: "dormant", count: 1)], dormant: false),
    ])

    XCTAssertEqual(p.items[1].live.rollup.map(\.state), ["working", "dormant"])
    XCTAssertEqual(p.items[1].live.rollup.map(\.count), [1, 1])
    XCTAssertFalse(p.render.rows[1].dimmed, "1 枚起きた workspace の行は減光が解ける")
    XCTAssertEqual(p.render.rows.count, rowCount, "行数は構造と絞り込みだけで決まる")
    XCTAssertEqual(p.render.query, "api")
    XCTAssertEqual(p.render.selected, 1)
    XCTAssertEqual(p.render.focusToken, token, "live 更新は focus を確定し直さない")
    XCTAssertTrue(p.render.fieldVisible, "一覧モードのまま")

    p.updateLiveStates([
      Self.ids[0]: .init(rollup: [], dormant: false),
      Self.ids[1]: .init(rollup: [], dormant: false),
      Self.ids[2]: .init(rollup: [], dormant: true),
    ])
    XCTAssertTrue(p.items[1].live.rollup.isEmpty, "0 件になったチップは消える")
    XCTAssertTrue(p.render.rows[1].dimmed, "起床済みタブが尽きた行は再び減光する")
    XCTAssertEqual(p.render.selected, 1)
    XCTAssertEqual(p.render.query, "api")
  }

  func testUpdateLiveStatesKeepsSubmenuAndShowsNewChipsOnReturn() {
    let p = palette()
    p.setItems(liveItems())
    send(p, down)
    send(p, right)
    XCTAssertEqual(p.render.breadcrumb, "‹ api-infra")

    p.updateLiveStates([
      Self.ids[0]: .init(rollup: [], dormant: false),
      Self.ids[1]: .init(rollup: [], dormant: false),
      Self.ids[2]: .init(rollup: [(state: "working", count: 1)], dormant: false),
    ])

    XCTAssertEqual(p.render.breadcrumb, "‹ api-infra", "live 更新は詳細メニューから引き戻さない")
    XCTAssertFalse(p.render.fieldVisible)

    key(p, kLeft)
    XCTAssertEqual(p.items[1].live.rollup.map(\.state), ["working"])
    XCTAssertFalse(p.render.rows[1].dimmed, "戻った一覧に最新の現在値が出る")
  }

  func testUpdateLiveStatesKeepsRenameInputAndCommitTarget() {
    let p = palette()
    var renamed: (UUID, String)?
    p.onRename = { renamed = ($0, $1) }
    p.setItems(liveItems())
    send(p, down)
    send(p, right)
    key(p, kReturn)
    type(p, "api-infra-2")

    p.updateLiveStates([
      Self.ids[0]: .init(rollup: [], dormant: false),
      Self.ids[1]: .init(rollup: [], dormant: false),
      Self.ids[2]: .init(rollup: [(state: "working", count: 1)], dormant: false),
    ])

    XCTAssertEqual(p.render.query, "api-infra-2", "打ちかけの名前を live 更新が消さない")
    XCTAssertTrue(p.render.rows.isEmpty, "改名モードのまま（一覧へ引き戻されない）")

    send(p, enter)
    XCTAssertEqual(renamed?.0, Self.ids[2], "改名の宛先は潜った先の workspace のまま")
    XCTAssertEqual(renamed?.1, "api-infra-2")
  }
}
