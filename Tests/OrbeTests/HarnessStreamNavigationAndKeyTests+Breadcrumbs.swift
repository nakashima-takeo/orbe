import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// パンくずの経路構築（深さ 4・役割なし子・孤立ノードのルート復帰前置）、畳みメニュー重複 ID 併記、
/// 幅に応じた 3 段階 `…` 畳み・極狭幅での非 0pt 消失・クリック遷移・未設定モデル表示を守る。
extension HarnessStreamNavigationAndKeyTests {
  private struct BreadcrumbRenderSnapshot {
    let labels: [String]
    let framesByText: [String: NSRect]
    let hasMenuButton: Bool
    let maxRightEdge: CGFloat

    func width(of exactText: String) -> CGFloat {
      framesByText[exactText]?.width ?? 0
    }
  }

  /// パンくずは深さ 4 の 5 ノード連鎖や役割なし子・孤立ノード（親 ID 不在・非 `s1` で `parentId == nil`）でも、
  /// 先頭が常に非現在のルート復帰（`← メイン`・`targetSessionId == nil`）になり、役割なし子は ID、末尾のみモデル対を持つ。
  func testBreadcrumbsDeepChainRolelessAndOrphanRootInvariant() {
    func session(
      _ id: String, seq: Int, parentId: String?, role: String? = nil, model: String? = nil
    ) -> HarnessStreamSessionSummary {
      HarnessStreamSessionSummary(
        id: id, seq: seq, kind: .claude, parentId: parentId, role: role, roleSource: nil,
        model: model, state: .idle, isConnected: false)
    }
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [
        session("s1", seq: 1, parentId: nil, model: "claude-opus-4-7"),
        session("s2", seq: 2, parentId: "s1", role: "plan"),
        session("s3", seq: 3, parentId: "s2", role: nil),
        session("s4", seq: 4, parentId: "s3", role: "spec-check"),
        session("s5", seq: 5, parentId: "s4", role: "test-writer", model: "claude-sonnet-4-6"),
        session("s9", seq: 9, parentId: "missing", role: "orphan", model: nil),
        session("s10", seq: 10, parentId: nil, role: "orphan-root", model: nil),
      ]
    )
    model.inspectSession("s5")
    XCTAssertEqual(model.breadcrumbs.map(\.id), ["s1", "s2", "s3", "s4", "s5"])
    XCTAssertEqual(
      model.breadcrumbs.map(\.label),
      [
        .key(.harnessBreadcrumbRootLabel), .raw("plan"), .raw("s3"), .raw("spec-check"),
        .raw("test-writer"),
      ])
    XCTAssertEqual(model.breadcrumbs.map(\.isCurrent), [false, false, false, false, true])
    XCTAssertEqual(
      model.breadcrumbs.last?.modelPair, .modelPair(kind: .claude, model: "claude-sonnet-4-6"))

    model.inspectSession("s9")
    XCTAssertEqual(model.breadcrumbs.map(\.id), ["s1", "s9"], "親不在の孤立ノードでも先頭にルート復帰ノードを前置する")
    XCTAssertEqual(model.breadcrumbs.map(\.targetSessionId), [nil, "s9"])
    XCTAssertEqual(
      model.breadcrumbs.map(\.label), [.key(.harnessBreadcrumbRootLabel), .raw("orphan")])
    XCTAssertEqual(model.breadcrumbs.map(\.isCurrent), [false, true])
    XCTAssertEqual(model.breadcrumbs.last?.modelPair, .modelPair(kind: .claude, model: nil))

    model.inspectSession("s10")
    XCTAssertEqual(
      model.breadcrumbs.map(\.id), ["s1", "s10"], "parentId が nil の非 s1 ノードでも先頭にルート復帰を前置する")
    XCTAssertEqual(model.breadcrumbs.map(\.targetSessionId), [nil, "s10"])
    XCTAssertEqual(
      model.breadcrumbs.map(\.label), [.key(.harnessBreadcrumbRootLabel), .raw("orphan-root")],
      "非 s1 ノードはメインへ化けさせず自身の役割名を保つ")
  }

  /// パンくずは 4 ノード以上のときだけ途中の祖先を畳め、畳んだ祖先メニューでは解決済み表示名が
  /// 2 件以上重複するノードにだけ `(<id>)` を併記する。
  func testBreadcrumbCollapseAndHiddenMenuDuplicateDisambiguation() throws {
    func crumbs(_ count: Int) -> [HarnessBreadcrumbCrumb] {
      (1...count).map { seq in
        HarnessBreadcrumbCrumb(
          id: "s\(seq)", targetSessionId: seq == 1 ? nil : "s\(seq)", label: .raw("s\(seq)"),
          modelPair: nil, isCurrent: seq == count)
      }
    }
    XCTAssertNil(HarnessBreadcrumbBar.collapse(crumbs(3), keepsParent: true), "3 ノードは畳まない")

    let withParent = try XCTUnwrap(HarnessBreadcrumbBar.collapse(crumbs(5), keepsParent: true))
    XCTAssertEqual(withParent.head.id, "s1")
    XCTAssertEqual(withParent.hidden.map(\.id), ["s2", "s3"])
    XCTAssertEqual(withParent.tail.map(\.id), ["s4", "s5"])
    XCTAssertEqual(withParent.tail.last?.isCurrent, true)

    let headOnly = try XCTUnwrap(HarnessBreadcrumbBar.collapse(crumbs(5), keepsParent: false))
    XCTAssertEqual(headOnly.hidden.map(\.id), ["s2", "s3", "s4"])
    XCTAssertEqual(headOnly.tail.map(\.id), ["s5"])

    let hidden: [HarnessBreadcrumbCrumb] = [
      .init(
        id: "s2", targetSessionId: "s2", label: .raw("reviewer"), disambiguationId: "s2",
        modelPair: nil, isCurrent: false),
      .init(id: "s3", targetSessionId: "s3", label: .raw("plan"), modelPair: nil, isCurrent: false),
      .init(
        id: "s4", targetSessionId: "s4", label: .raw("reviewer"), disambiguationId: "s4",
        modelPair: nil, isCurrent: false),
      .init(id: "s5", targetSessionId: "s5", label: .raw("s5"), modelPair: nil, isCurrent: false),
    ]
    let ja = LocalizationStore(language: .ja)
    XCTAssertEqual(
      HarnessBreadcrumbBar.hiddenMenuTitles(hidden, localization: ja),
      ["reviewer (s2)", "plan", "reviewer (s4)", "s5"],
      "会話全体で解決済みの識別用 ID があるノードにだけ (<id>) を併記する")

    let localizedPair: [HarnessBreadcrumbCrumb] = [
      .init(
        id: "s2", targetSessionId: "s2", label: .key(.harnessBreadcrumbRootLabel),
        disambiguationId: "s2", modelPair: nil, isCurrent: false),
      .init(
        id: "s3", targetSessionId: "s3", label: .raw("メイン"), disambiguationId: "s3",
        modelPair: nil, isCurrent: false),
    ]
    XCTAssertEqual(
      HarnessBreadcrumbBar.hiddenMenuTitles(localizedPair, localization: ja),
      ["メイン (s2)", "メイン (s3)"], "ローカライズ後のラベルへ解決済みの識別用 ID を添える")
    XCTAssertEqual(
      HarnessBreadcrumbBar.hiddenMenuTitles(
        localizedPair, localization: LocalizationStore(language: .en)),
      ["Main (s2)", "メイン (s3)"], "解決済みの識別用 ID は言語・畳み幅に依らず一貫して出る")
  }

  /// 5 ノードのパンくずバーは十分な幅で全ノードを出し、収まらない幅ではモデル名が実際に省略されるより先に
  /// 直前親を残した `…` 畳みを発動し、さらに狭い幅では直前親も畳む。
  func testBreadcrumbBarCollapsesProgressivelyAcrossWidths() throws {
    enableSwiftUIAccessibility()
    let crumbs: [HarnessBreadcrumbCrumb] = [
      .init(
        id: "s1", targetSessionId: nil, label: .key(.harnessBreadcrumbRootLabel),
        modelPair: nil, isCurrent: false),
      .init(id: "s3", targetSessionId: "s3", label: .raw("s3"), modelPair: nil, isCurrent: false),
      .init(
        id: "s5", targetSessionId: "s5", label: .raw("explorer"), modelPair: nil, isCurrent: false),
      .init(
        id: "s6", targetSessionId: "s6", label: .raw("spec-check"), modelPair: nil,
        isCurrent: false),
      .init(
        id: "s7", targetSessionId: "s7", label: .raw("test-writer"),
        modelPair: .modelPair(kind: .codex, model: "gpt-5.4"), isCurrent: true),
    ]

    let wide = try renderBreadcrumbSnapshot(crumbs: crumbs, width: 520)
    XCTAssertTrue(wide.labels.contains("explorer"), "十分な幅では途中の祖先をすべて表示する: \(wide.labels)")
    XCTAssertTrue(wide.labels.contains("spec-check"))
    XCTAssertFalse(wide.hasMenuButton, "全ノードが収まる幅では … メニューを出さない")
    let fullModelWidth = wide.width(of: "gpt-5.4")
    XCTAssertGreaterThan(fullModelWidth, 0)

    let medium = try renderBreadcrumbSnapshot(crumbs: crumbs, width: 390)
    XCTAssertTrue(medium.hasMenuButton, "全ノードが収まらない幅では … 畳みを発動する: \(medium.labels)")
    XCTAssertFalse(medium.labels.contains("explorer"), "途中祖先 explorer は … へ畳まれる")
    XCTAssertTrue(medium.labels.contains("spec-check"), "直前の親 spec-check は残る")
    XCTAssertEqual(
      medium.width(of: "gpt-5.4"), fullModelWidth, accuracy: 0.5,
      "4 段以上の中間幅ではモデル名省略に先立って … 畳みが発動し、モデル名は非省略を保つ")

    let narrow = try renderBreadcrumbSnapshot(crumbs: crumbs, width: 300)
    XCTAssertTrue(narrow.hasMenuButton, "さらに狭い幅でも … 畳みを維持する: \(narrow.labels)")
    XCTAssertFalse(narrow.labels.contains("spec-check"), "直前の親 spec-check も … へ畳まれる")
    XCTAssertGreaterThan(narrow.width(of: "gpt-5.4"), 0, "狭幅でもモデル名が 0pt 消失しない")
    XCTAssertGreaterThan(narrow.width(of: "test-writer"), 0, "狭幅でも現在ノード名が 0pt 消失しない")
  }

  /// 直前親まで畳んでも収まらない極狭幅でも `← メイン`・`/`・`…`・`(<CLI>)` を欠かさず現在名・モデル名とも
  /// 0pt 消失させないこと、祖先クリック遷移、およびモデル未設定時の CLI 単独表記を守る。
  func testBreadcrumbBarExtremeNarrowPreservesAllPartsClickAndUnsetModel() throws {
    enableSwiftUIAccessibility()
    let longCurrent = "very-long-subagent-role-name"
    let longModel = "sonnet-4-6-extended-preview"
    let longCrumbs: [HarnessBreadcrumbCrumb] = [
      .init(
        id: "s1", targetSessionId: nil, label: .key(.harnessBreadcrumbRootLabel),
        modelPair: nil, isCurrent: false),
      .init(id: "s2", targetSessionId: "s2", label: .raw("plan"), modelPair: nil, isCurrent: false),
      .init(
        id: "s3", targetSessionId: "s3", label: .raw("explorer"), modelPair: nil, isCurrent: false),
      .init(
        id: "s4", targetSessionId: "s4", label: .raw(longCurrent),
        modelPair: .modelPair(kind: .claude, model: "claude-\(longModel)"), isCurrent: true),
    ]

    let wide = try renderBreadcrumbSnapshot(crumbs: longCrumbs, width: 640)
    let extremeWidth: CGFloat = 270
    let extreme = try renderBreadcrumbSnapshot(crumbs: longCrumbs, width: extremeWidth)
    XCTAssertTrue(extreme.hasMenuButton, "極狭幅では … 畳みが発動する")
    XCTAssertGreaterThan(wide.width(of: "メイン"), 0)
    XCTAssertGreaterThan(wide.width(of: "(claude)"), 0)
    XCTAssertEqual(
      extreme.width(of: "メイン"), wide.width(of: "メイン"), accuracy: 0.5,
      "極狭幅でも先頭リンク『メイン』を縮めない")
    XCTAssertEqual(
      extreme.width(of: "(claude)"), wide.width(of: "(claude)"), accuracy: 0.5,
      "極狭幅でも (<CLI>) 接尾辞を縮めない")
    XCTAssertGreaterThan(extreme.width(of: "/"), 0, "区切りスラッシュを欠かさない")
    let extremeCurrentWidth = extreme.width(of: longCurrent)
    let extremeModelWidth = extreme.width(of: longModel)
    XCTAssertGreaterThan(extremeModelWidth, 20, "長い現在ノード名があってもモデル名が極端に圧潰・0pt 消失しない")
    XCTAssertGreaterThan(extremeCurrentWidth, 20, "長いモデル名があっても現在ノード名が極端に圧潰・0pt 消失しない")
    XCTAssertEqual(
      extremeCurrentWidth, extremeModelWidth, accuracy: 12,
      "同優先度で幅を分け合い、現在ノードとモデル名の片方だけが潰れない")
    XCTAssertLessThan(extremeModelWidth, wide.width(of: longModel), "極狭幅では長いモデル名が縮んで収まる")
    XCTAssertLessThanOrEqual(extreme.maxRightEdge, extremeWidth + 1, "極狭幅でもバー右端をはみ出さない")

    // クリック遷移とモデル未設定時の括弧なし CLI 単独表記。
    var selected: [String?] = []
    let unsetCrumbs: [HarnessBreadcrumbCrumb] = [
      .init(
        id: "s1", targetSessionId: nil, label: .key(.harnessBreadcrumbRootLabel),
        modelPair: nil, isCurrent: false),
      .init(id: "s2", targetSessionId: "s2", label: .raw("plan"), modelPair: nil, isCurrent: false),
      .init(
        id: "s3", targetSessionId: "s3", label: .raw("s3"),
        modelPair: .modelPair(kind: .agy, model: nil), isCurrent: true),
    ]
    _ = try renderBreadcrumbSnapshot(
      crumbs: unsetCrumbs,
      width: 480,
      onSelect: { selected.append($0) },
      inspect: { interactive, nodes in
        XCTAssertTrue(interactive.labels.contains("agy"), "モデル未設定時は CLI 名を単独表示する")
        XCTAssertFalse(interactive.labels.contains("(agy)"), "モデル未設定時は括弧付きにしない")
        let backButton = try XCTUnwrap(self.findButton(titled: "メイン", in: nodes))
        let ancestorButton = try XCTUnwrap(self.findButton(titled: "plan", in: nodes))
        XCTAssertTrue(backButton.performPress())
        XCTAssertTrue(ancestorButton.performPress())
      })
    XCTAssertEqual(selected, [nil, "s2"], "先頭リンクは親復帰の nil、中間祖先は対象セッション ID を通知する")
  }

  private func renderBreadcrumbSnapshot(
    crumbs: [HarnessBreadcrumbCrumb],
    width: CGFloat,
    onSelect: @escaping (String?) -> Void = { _ in },
    inspect: ((BreadcrumbRenderSnapshot, [AXNode]) throws -> Void)? = nil
  ) throws -> BreadcrumbRenderSnapshot {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 60),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessBreadcrumbBar(crumbs: crumbs, onSelectSession: onSelect)
        .frame(width: width)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }
    hosting.layoutSubtreeIfNeeded()
    var nodes: [AXNode] = []
    pumpMain(
      until: {
        hosting.layoutSubtreeIfNeeded()
        nodes = (try? self.accessibilityNodes(in: window)) ?? []
        return nodes.contains { $0.role == .staticText && $0.frame.width > 0 }
      }, "パンくずバーの AX 幾何計算が完了する")
    var labels: [String] = []
    var framesByText: [String: NSRect] = [:]
    for node in nodes {
      for candidate in [node.title, node.stringValue, node.label] {
        let trimmed = (candidate ?? "").trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
          labels.append(trimmed)
          if framesByText[trimmed] == nil, node.frame.width > 0 {
            framesByText[trimmed] = node.frame
          }
          break
        }
      }
    }
    let hasMenuButton = nodes.contains { $0.role == .menuButton || $0.role == .popUpButton }
    let maxRightEdge =
      nodes.filter { $0.role == .staticText || $0.role == .button || $0.role == .menuButton }
      .map(\.frame.maxX).max() ?? 0
    let snapshot = BreadcrumbRenderSnapshot(
      labels: labels, framesByText: framesByText, hasMenuButton: hasMenuButton,
      maxRightEdge: maxRightEdge)
    try inspect?(snapshot, nodes)
    return snapshot
  }
}
