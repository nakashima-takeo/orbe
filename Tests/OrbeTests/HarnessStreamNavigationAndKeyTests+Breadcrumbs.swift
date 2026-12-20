import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// パンくずの経路構築（深さ 4・役割なし子・孤立ノードのルート復帰前置）と、幅に応じた 3 段階 `…` 畳みを守る。
extension HarnessStreamNavigationAndKeyTests {
  private struct BreadcrumbRenderSnapshot {
    let labels: [String]
    let hasMenuButton: Bool
    let modelWidth: CGFloat
    let currentWidth: CGFloat
  }

  /// パンくずは深さ 4 の 5 ノード連鎖や役割なし子・親不在の孤立ノードでも、先頭が常に非現在のルート復帰
  /// （`← メイン`・`targetSessionId == nil`）になり、役割なし子は ID、末尾のみモデル対を持つ。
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
    XCTAssertEqual(model.breadcrumbs.map(\.id), ["s1", "s9"], "孤立ノードでも先頭にルート復帰ノードを前置する")
    XCTAssertEqual(model.breadcrumbs.map(\.targetSessionId), [nil, "s9"])
    XCTAssertEqual(
      model.breadcrumbs.map(\.label), [.key(.harnessBreadcrumbRootLabel), .raw("orphan")])
    XCTAssertEqual(model.breadcrumbs.map(\.isCurrent), [false, true])
    XCTAssertEqual(model.breadcrumbs.last?.modelPair, .modelPair(kind: .claude, model: nil))
  }

  /// パンくずは 4 ノード以上のときだけ途中の祖先を畳め、先頭・直前の親・現在ノードを残す形と、直前の親も畳む形を持つ。
  func testBreadcrumbCollapseKeepsHeadParentAndCurrent() throws {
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
  }

  /// 5 ノードのパンくずバーは十分な幅で全ノードを出し、全ノードが収まらない幅ではモデル名省略に先立って
  /// `…` へ直前親を残して畳み、さらに狭い幅では直前親も畳む。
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

    let medium = try renderBreadcrumbSnapshot(crumbs: crumbs, width: 390)
    XCTAssertTrue(medium.hasMenuButton, "全ノードが収まらない幅では … 畳みを発動する: \(medium.labels)")
    XCTAssertFalse(medium.labels.contains("explorer"), "途中祖先 explorer は … へ畳まれる")
    XCTAssertTrue(medium.labels.contains("spec-check"), "直前の親 spec-check は残る")
    XCTAssertTrue(medium.labels.contains("test-writer"))
    XCTAssertTrue(medium.labels.contains("gpt-5.4"))

    let narrow = try renderBreadcrumbSnapshot(crumbs: crumbs, width: 300)
    XCTAssertTrue(narrow.hasMenuButton, "さらに狭い幅でも … 畳みを維持する: \(narrow.labels)")
    XCTAssertFalse(narrow.labels.contains("spec-check"), "直前の親 spec-check も … へ畳まれる")
    XCTAssertTrue(narrow.labels.contains("test-writer"))
    XCTAssertTrue(narrow.labels.contains("(codex)"))
    XCTAssertGreaterThan(narrow.modelWidth, 0, "狭幅でもモデル名が 0pt 消失しない")
    XCTAssertGreaterThan(narrow.currentWidth, 0, "狭幅でも現在ノード名が 0pt 消失しない")
  }

  private func renderBreadcrumbSnapshot(
    crumbs: [HarnessBreadcrumbCrumb], width: CGFloat
  ) throws -> BreadcrumbRenderSnapshot {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 60),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessBreadcrumbBar(crumbs: crumbs, onSelectSession: { _ in })
        .frame(width: width)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }
    hosting.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    hosting.layoutSubtreeIfNeeded()
    let nodes = try accessibilityNodes(in: window)
    let labels = nodes.compactMap { node -> String? in
      for candidate in [node.title, node.stringValue, node.label] {
        let trimmed = (candidate ?? "").trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
      }
      return nil
    }
    let hasMenuButton = nodes.contains { $0.role == .menuButton || $0.role == .popUpButton }
    let modelWidth = nodes.first { $0.stringValue == "gpt-5.4" }?.frame.width ?? 0
    let currentWidth = nodes.first { $0.stringValue == "test-writer" }?.frame.width ?? 0
    return BreadcrumbRenderSnapshot(
      labels: labels, hasMenuButton: hasMenuButton, modelWidth: modelWidth,
      currentWidth: currentWidth)
  }
}
