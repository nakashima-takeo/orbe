import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 実 `HarnessWorkGroupRowView` の描画契約（まとめ行の単一ステップ詳細 vs 複数ステップのロール一覧・
/// 展開ステップ行の短縮モデル名と `開く ›` ボタン独立動作・長い `note` でのボタン保護）を守る。
extension HarnessStreamWorkGroupTests {
  private static var noFileLinks: HarnessFileLinkContext {
    HarnessFileLinkContext(
      model: .preview(screenMode: .stream(banner: nil)), scope: HarnessFileReferenceScope())
  }

  private struct SingleStepDetailCase {
    let label: String
    let entries: [HarnessEntry]
    let expectedDetail: String
  }

  /// 実 `HarnessWorkGroupRowView` で、見出し詳細へ委譲先ロール一覧が並び、展開ステップ行へ短縮モデル名
  /// （`(<CLI>)` 非併記・`<CLI>-` 接頭辞除去）と `開く ›` ボタンが描画され、ステップ行の開閉トグルと
  /// `開く ›` の子遷移が干渉せず独立動作すること、および長い動的 `note` でも `開く ›` が右端外へ押し出されないことを守る。
  func testWorkGroupRowViewShowsDelegatedRolesHeaderAndExpandedStepModelAndOpenButton() throws {
    enableSwiftUIAccessibility()
    let group = try unwrapWorkGroup(
      mapCommitted([
        agentStarted(child: "s2", role: "plan", kind: .codex, model: "gpt-5.4-codex"),
        agentStarted(
          child: "s3", role: "reviewer", kind: .claude, model: "claude-opus-4-6",
          group: String(repeating: "long-group-", count: 8)),
      ]).first)
    var toggledIds: [String] = []
    var openedIds: [String] = []
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 280),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessWorkGroupRowView(
        group: group,
        fileLinks: Self.noFileLinks,
        isLogExpanded: { $0 == group.id },
        onToggle: { toggledIds.append($0) },
        onOpenSession: { openedIds.append($0) }
      )
      .frame(width: 420)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }

    let buttons = try accessibilityNodes(in: window).filter { $0.role == .button }
    assertDelegatedStepModelLabels(in: buttons)
    try assertOpenAndStepButtonsIndependent(
      in: buttons, window: window, group: group, toggledIds: { toggledIds },
      openedIds: { openedIds })
  }

  /// 単一ステップの委譲・子報告・子質問はまとめ行見出しの詳細が `<動詞> · <要約>` になり、
  /// 複数ステップ時（ツール＋委譲など）のみ委譲先ロール一覧へ切り替わることを守る。
  func testWorkGroupRowViewSingleStepDetailUsesVerbAndSummaryWhileMultiStepUsesRoles() throws {
    enableSwiftUIAccessibility()
    let singleCases: [SingleStepDetailCase] = [
      SingleStepDetailCase(
        label: "単一委譲（起動）", entries: [agentStarted(child: "s2", role: "plan")],
        expectedDetail: "委譲 · plan"),
      SingleStepDetailCase(
        label: "単一委譲（継続）", entries: [.agentResumed(child: "s2", childKind: .agy, group: nil)],
        expectedDetail: "委譲 · plan"),
      SingleStepDetailCase(
        label: "単一子報告",
        entries: [
          .delivered(items: [
            HarnessDeliveredItem(kind: .childDone, summary: "s2（plan）完了", shown: "詳細")
          ])
        ],
        expectedDetail: "報告 · s2（plan）完了"
      ),
      SingleStepDetailCase(
        label: "単一子質問",
        entries: [
          .delivered(items: [
            HarnessDeliveredItem(kind: .childQuestion, summary: "s2（plan）からの質問", shown: "方針確認")
          ])
        ],
        expectedDetail: "質問 · s2（plan）からの質問"
      ),
    ]
    for item in singleCases {
      let group = try unwrapWorkGroup(mapCommitted(item.entries).first)
      let header = try renderWorkGroupHeaderLabel(group)
      XCTAssertTrue(
        header.contains(item.expectedDetail),
        "\(item.label): まとめ行詳細に '\(item.expectedDetail)' が出る: \(header)")
    }

    // 複数ステップ（ツール + 委譲）は単一ステップ要約ではなく委譲ロール一覧を併記する。
    let multiGroup = try unwrapWorkGroup(
      mapCommitted([
        .tool(tool("t1", kind: "read", output: "ok")),
        agentStarted(child: "s2", role: "plan"),
      ]).first)
    let multiHeader = try renderWorkGroupHeaderLabel(multiGroup)
    XCTAssertTrue(multiHeader.contains("plan"), "複数ステップは委譲先ロール一覧を併記する: \(multiHeader)")
    XCTAssertFalse(multiHeader.contains("委譲 · plan"), "複数ステップでは単一ステップ要約へ倒さない: \(multiHeader)")
  }

  private func assertDelegatedStepModelLabels(in buttons: [AXNode]) {
    let buttonLabels = buttons.map {
      [$0.label, $0.title].compactMap { $0 }.joined(separator: " ")
    }
    XCTAssertTrue(
      buttonLabels.contains { $0.contains("plan, reviewer") },
      "まとめ行見出しに初出順の委譲ロール一覧を併記する: \(buttonLabels)")
    XCTAssertTrue(
      buttonLabels.contains {
        $0.contains("plan") && $0.contains("gpt-5.4-codex") && !$0.contains("(codex)")
      },
      "展開ステップ行のモデル表記は短縮名のみで (codex) を併記しない: \(buttonLabels)")
    XCTAssertTrue(
      buttonLabels.contains {
        $0.contains("reviewer") && $0.contains("opus-4-6")
          && !$0.contains("claude-opus-4-6") && !$0.contains("(claude)")
      },
      "展開ステップ行のモデル表記は <CLI>- 接頭辞を除き (claude) を併記しない: \(buttonLabels)")
  }

  private func assertOpenAndStepButtonsIndependent(
    in buttons: [AXNode],
    window: NSWindow,
    group: HarnessWorkGroup,
    toggledIds: () -> [String],
    openedIds: () -> [String]
  ) throws {
    let openTitle = L10n.string(.harnessActionOpen, .ja)
    let openButtons = buttons.filter {
      [$0.label, $0.title].compactMap { $0 }.joined(separator: " ") == openTitle
    }
    XCTAssertEqual(openButtons.count, 2, "2 件の委譲ステップそれぞれへ独立した『開く』ボタンを置く")
    for openButton in openButtons {
      XCTAssertLessThanOrEqual(
        openButton.frame.maxX, window.frame.maxX + 1,
        "長い note があっても『開く』ボタンがコンテナ右端外へ押し出されない")
    }
    XCTAssertTrue(openButtons[0].performPress())
    XCTAssertEqual(openedIds(), ["s2"], "『開く』ボタンは子セッション遷移のみ発火する")
    XCTAssertTrue(toggledIds().isEmpty, "『開く』ボタン押下はステップ行の開閉トグルと干渉しない")

    let stepButton = try XCTUnwrap(
      buttons.first {
        let text = [$0.label, $0.title].compactMap { $0 }.joined(separator: " ")
        return text.contains("reviewer") && text.contains("opus-4-6")
      }, "展開ステップ行の本体トグルボタンが存在する")
    XCTAssertTrue(stepButton.performPress())
    XCTAssertEqual(toggledIds(), [group.steps[1].id], "ステップ行本体クリックで第 2 段開閉が発火する")
    XCTAssertEqual(openedIds(), ["s2"], "ステップ行本体クリックは子セッション遷移へ干渉しない")
  }

  private func renderWorkGroupHeaderLabel(_ group: HarnessWorkGroup) throws -> String {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 120),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessWorkGroupRowView(
        group: group, fileLinks: Self.noFileLinks, isLogExpanded: { _ in false },
        onToggle: { _ in }, onOpenSession: { _ in }
      )
      .frame(width: 640)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    defer { window.contentView = nil }
    let headerButton = try XCTUnwrap(
      try accessibilityNodes(in: window).first { $0.role == .button })
    return [headerButton.label, headerButton.title].compactMap { $0 }.joined(separator: " ")
  }
}
