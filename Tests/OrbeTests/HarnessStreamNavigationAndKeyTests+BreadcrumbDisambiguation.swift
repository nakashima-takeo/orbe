import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 会話全体の重複識別 ID 解決（セッション一覧・パンくず本体・畳みメニューの横断一致）と、
/// 重複識別 ID を含む 470pt 狭幅・極狭幅でのレイアウト保護および祖先識別 ID クリック遷移を守る。
extension HarnessStreamNavigationAndKeyTests {
  /// 会話全体の重複識別 ID 解決（同一役割 2 件以上・サニタイズ後重複・役割なし子と ID 同名役割子の衝突・
  /// ルート除外・重複なし空）がセッション一覧・パンくず本体・畳みメニューで横断一致し、
  /// 4 ノード以上の `…` 畳みでは畳み件数や言語に依らず会話全体で解決した識別用 ID を一貫して併記する。
  func testBreadcrumbCollapseAndDisambiguationCrossSurfaceConsistency() throws {
    let uniqueSessions = [
      disambiguationSession("s1", seq: 1, parentId: nil, role: "plan"),
      disambiguationSession("s2", seq: 2, parentId: "s1", role: "plan"),
      disambiguationSession("s3", seq: 3, parentId: "s2", role: nil),
    ]
    XCTAssertTrue(
      HarnessSessionPresentation.disambiguationIds(for: uniqueSessions).isEmpty,
      "ルートの役割は集計対象外のため非ルート単独の plan と重複しない")

    let sessions = [
      disambiguationSession("s1", seq: 1, parentId: nil, role: "plan"),
      disambiguationSession("s2", seq: 2, parentId: "s1", role: "reviewer"),
      disambiguationSession("s3", seq: 3, parentId: "s2", role: "plan"),
      disambiguationSession("s4", seq: 4, parentId: "s3", role: nil),
      disambiguationSession("s5", seq: 5, parentId: "s4", role: "rev\u{202E}iewer"),
      disambiguationSession("s6", seq: 6, parentId: "s1", role: "s4"),
      disambiguationSession("s7", seq: 7, parentId: "s1", role: " \u{202E} "),
    ]
    let expectedIds = ["s2": "s2", "s5": "s5", "s6": "s6"]
    XCTAssertEqual(
      HarnessSessionPresentation.disambiguationIds(for: sessions), expectedIds,
      "サニタイズ後の重複と役割なし子 ID 衝突で表示名 != 自身 ID の非ルートだけに ID を割り当てる")

    let paletteRows = HarnessSessionsPaletteModel.buildRows(
      sessions: sessions, inquiries: [], activeSessionId: "s5")
    XCTAssertEqual(
      Dictionary(
        uniqueKeysWithValues: paletteRows.compactMap { row in
          row.disambiguationId.map { (row.summary.id, $0) }
        }),
      expectedIds,
      "セッション一覧の disambiguationId が共通規則と完全一致する")

    let model = HarnessStreamModel.preview(screenMode: .stream(banner: nil), sessions: sessions)
    model.inspectSession("s3")
    XCTAssertNil(HarnessBreadcrumbBar.collapse(model.breadcrumbs, keepsParent: true), "3 ノードは畳まない")
    model.inspectSession("s7")
    XCTAssertEqual(model.breadcrumbs.map(\.label), [.key(.harnessBreadcrumbRootLabel), .raw("s7")])
    XCTAssertEqual(model.breadcrumbs.map(\.disambiguationId), [nil, nil])
    model.inspectSession("s6")
    XCTAssertEqual(
      model.breadcrumbs.map(\.disambiguationId), [nil, "s6"],
      "パンくず経路外の役割なし子 s4 と衝突する s6 にも識別用 ID を添える")
    model.inspectSession("s4")
    XCTAssertEqual(
      model.breadcrumbs.map(\.disambiguationId), [nil, "s2", nil, nil],
      "表示名が自身 ID と一致する役割なし子 s4 には付けず、経路外の s5 と重複する祖先 s2 には付ける")

    model.inspectSession("s5")
    XCTAssertEqual(model.breadcrumbs.map(\.id), ["s1", "s2", "s3", "s4", "s5"])
    XCTAssertEqual(
      model.breadcrumbs.map(\.disambiguationId), [nil, "s2", nil, nil, "s5"],
      "祖先 s2 と現在ノード s5 の双方へ識別用 ID を添える")
    try assertCollapsedHiddenMenuTitles(model.breadcrumbs)
  }

  /// 重複識別 ID を持つ長い役割名のパンくずを幅 470pt で描画しても、先頭リンク・祖先 ID・現在 ID・`(<CLI>)` を
  /// 縮めず、祖先名・現在名・モデル名がいずれも 0pt 消失せず重なりなく収まり、極狭幅でも識別用 ID を保護し、
  /// 祖先 ID のタップでその祖先へ移れる。
  func testBreadcrumbBarDuplicateIdsAt470ptNarrowAndAncestorIdTap() throws {
    enableSwiftUIAccessibility()
    let longRole = "architecture-reviewer-primary"
    let longModel = "sonnet-4-6-extended"
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [
        disambiguationSession("s1", seq: 1, parentId: nil, role: nil, model: "claude-opus-4-7"),
        disambiguationSession(
          "s12", seq: 12, parentId: "s1", role: longRole, kind: .codex, model: "gpt-5.4"),
        disambiguationSession(
          "s13", seq: 13, parentId: "s12", role: longRole, kind: .claude,
          model: "claude-\(longModel)"),
      ],
      inspectedSessionId: "s13")
    let crumbs = model.breadcrumbs
    XCTAssertEqual(crumbs.map(\.disambiguationId), [nil, "s12", "s13"])

    let wide = try renderBreadcrumbSnapshot(crumbs: crumbs, width: 720)
    let narrowWidth: CGFloat = 470
    let narrow = try renderBreadcrumbSnapshot(crumbs: crumbs, width: narrowWidth)
    for fixed in ["メイン", "s12", "s13", "(claude)"] {
      XCTAssertGreaterThan(wide.width(of: fixed), 0, "基準幅で '\(fixed)' が描画される")
      XCTAssertEqual(
        narrow.width(of: fixed), wide.width(of: fixed), accuracy: 0.5,
        "幅 470pt でも固定要素 '\(fixed)' を縮めない")
    }

    let wideAncestorRole = try XCTUnwrap(wide.buttonFrames(of: longRole).first)
    let wideCurrentRole = try XCTUnwrap(wide.staticTextFrames(of: longRole).first)
    let ancestorRoleFrame = try XCTUnwrap(narrow.buttonFrames(of: longRole).first)
    let currentRoleFrame = try XCTUnwrap(narrow.staticTextFrames(of: longRole).first)
    let ancestorIdFrame = try XCTUnwrap(narrow.staticTextFrames(of: "s12").first)
    let currentIdFrame = try XCTUnwrap(narrow.staticTextFrames(of: "s13").first)
    let modelFrame = try XCTUnwrap(narrow.staticTextFrames(of: longModel).first)

    XCTAssertGreaterThan(ancestorRoleFrame.width, 20, "幅 470pt で祖先名が押し潰れない")
    XCTAssertGreaterThan(currentRoleFrame.width, 20, "幅 470pt で現在ノード名が押し潰れない")
    XCTAssertGreaterThan(modelFrame.width, 20, "幅 470pt でモデル名が押し潰れない")
    XCTAssertLessThan(ancestorRoleFrame.width, wideAncestorRole.width)
    XCTAssertLessThan(currentRoleFrame.width, wideCurrentRole.width)
    XCTAssertLessThanOrEqual(narrow.maxRightEdge, narrowWidth + 1, "幅 470pt のバー右端をはみ出さない")
    XCTAssertLessThanOrEqual(ancestorRoleFrame.maxX, ancestorIdFrame.minX + 0.5)
    XCTAssertLessThan(ancestorIdFrame.maxX, currentRoleFrame.minX)
    XCTAssertLessThanOrEqual(currentRoleFrame.maxX, currentIdFrame.minX + 0.5)
    XCTAssertLessThan(currentIdFrame.maxX, modelFrame.minX)

    let extreme = try renderBreadcrumbSnapshot(crumbs: crumbs, width: 260)
    for id in ["s12", "s13"] {
      XCTAssertEqual(
        extreme.width(of: id), wide.width(of: id), accuracy: 0.5,
        "極狭幅でも識別用 ID '\(id)' を縮めない")
    }
    assertAncestorDisambiguationIdClick(
      crumbs: crumbs, width: narrowWidth, id: "s12", expectedTarget: "s12")
  }

  /// 中間祖先ホバーは役割名と識別用 ID の 0pt 境界跨ぎで enter/exit が逆転しても消灯せず、
  /// 対象自身の離脱や別ノード移動でも一貫したホバー対象を保つ。
  func testBreadcrumbAncestorHoverSurvivesZeroPointBoundaryCrossing() {
    var current: HarnessBreadcrumbBar.AncestorHoverTarget?

    current = HarnessBreadcrumbBar.updatedAncestorHover(
      current: current, target: .label("s12"), isHovered: true)
    XCTAssertEqual(current?.crumbId, "s12")

    // label → disambiguationId への 0pt 境界跨ぎ（enter 先行 → 旧パーツ exit 後着）でも消灯しない。
    current = HarnessBreadcrumbBar.updatedAncestorHover(
      current: current, target: .disambiguationId("s12"), isHovered: true)
    current = HarnessBreadcrumbBar.updatedAncestorHover(
      current: current, target: .label("s12"), isHovered: false)
    XCTAssertEqual(current, .disambiguationId("s12"))
    XCTAssertEqual(current?.crumbId, "s12")

    // 逆向き（disambiguationId → label）の逆転でも消灯しない。
    current = HarnessBreadcrumbBar.updatedAncestorHover(
      current: current, target: .label("s12"), isHovered: true)
    current = HarnessBreadcrumbBar.updatedAncestorHover(
      current: current, target: .disambiguationId("s12"), isHovered: false)
    XCTAssertEqual(current, .label("s12"))

    // 別祖先へ移った直後に旧祖先の exit が届いても新祖先のホバーを消さない。
    current = HarnessBreadcrumbBar.updatedAncestorHover(
      current: current, target: .label("s13"), isHovered: true)
    current = HarnessBreadcrumbBar.updatedAncestorHover(
      current: current, target: .label("s12"), isHovered: false)
    XCTAssertEqual(current, .label("s13"))

    // 現在ホバー中パーツ自身の exit で消灯する。
    current = HarnessBreadcrumbBar.updatedAncestorHover(
      current: current, target: .label("s13"), isHovered: false)
    XCTAssertNil(current)
  }

  private func disambiguationSession(
    _ id: String,
    seq: Int,
    parentId: String?,
    role: String?,
    kind: HarnessAgentKind = .claude,
    model: String = "claude-opus-4-7"
  ) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: id, seq: seq, kind: kind, parentId: parentId, role: role, roleSource: nil,
      model: model, state: .idle)
  }

  private func assertCollapsedHiddenMenuTitles(_ crumbs: [HarnessBreadcrumbCrumb]) throws {
    let withParent = try XCTUnwrap(HarnessBreadcrumbBar.collapse(crumbs, keepsParent: true))
    XCTAssertEqual(withParent.head.id, "s1")
    XCTAssertEqual(withParent.hidden.map(\.id), ["s2", "s3"])
    XCTAssertEqual(withParent.tail.map(\.id), ["s4", "s5"])
    XCTAssertEqual(withParent.tail.last?.isCurrent, true)

    let headOnly = try XCTUnwrap(HarnessBreadcrumbBar.collapse(crumbs, keepsParent: false))
    XCTAssertEqual(headOnly.hidden.map(\.id), ["s2", "s3", "s4"])
    XCTAssertEqual(headOnly.tail.map(\.id), ["s5"])

    for loc in [LocalizationStore(language: .ja), LocalizationStore(language: .en)] {
      XCTAssertEqual(
        HarnessBreadcrumbBar.hiddenMenuTitles(withParent.hidden, localization: loc),
        ["reviewer (s2)", "plan"],
        "直前親を残す畳み幅でも会話全体で解決した識別用 ID を添える")
      XCTAssertEqual(
        HarnessBreadcrumbBar.hiddenMenuTitles(headOnly.hidden, localization: loc),
        ["reviewer (s2)", "plan", "s4"],
        "直前親まで畳む幅でも識別用 ID の有無がぶれない")
    }
  }

  private func assertAncestorDisambiguationIdClick(
    crumbs: [HarnessBreadcrumbCrumb],
    width: CGFloat,
    id: String,
    expectedTarget: String
  ) {
    var selected: [String?] = []
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 60),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessBreadcrumbBar(crumbs: crumbs, onSelectSession: { selected.append($0) })
        .frame(width: width)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }
    placeOffscreen(window)
    _ = holdUntilTestEnds(window)
    var idScreenFrame: NSRect = .zero
    pumpMain(
      until: {
        hosting.layoutSubtreeIfNeeded()
        let nodes = (try? self.accessibilityNodes(in: window)) ?? []
        if let idNode = nodes.first(where: {
          $0.role == .staticText && ($0.stringValue ?? $0.title) == id && $0.frame.width > 0
        }) {
          idScreenFrame = idNode.frame
          return true
        }
        return false
      }, "オフスクリーン窓上で祖先識別 ID の AX 位置を取得する")
    let clickPoint = window.convertPoint(
      fromScreen: NSPoint(x: idScreenFrame.midX, y: idScreenFrame.midY))
    deliverClick(at: clickPoint, in: window)
    XCTAssertEqual(selected, [expectedTarget], "祖先ノードの識別用 ID をクリックしてもその祖先へ遷移する")
  }
}
