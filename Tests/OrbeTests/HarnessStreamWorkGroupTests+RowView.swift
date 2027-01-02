import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessStreamWorkGroupTests {
  private static var noFileLinks: HarnessFileLinkContext {
    HarnessFileLinkContext(
      model: .preview(screenMode: .stream(banner: nil)), scope: HarnessFileReferenceScope())
  }

  private struct StoppedStepCase {
    let label: String
    let entries: [HarnessEntry]
    let isStopped: Bool
  }

  private struct SingleStepDetailCase {
    let label: String
    let entries: [HarnessEntry]
    let expectedDetail: String
  }

  func testWorkGroupRowViewShowsDelegatedAgentsHeaderAndExpandedStepModelAndOpenButton() throws {
    enableSwiftUIAccessibility()
    let group = try unwrapWorkGroup(
      mapCommitted([
        agentStarted(child: "s2", agent: "plan", kind: .codex, model: "gpt-5.4-codex"),
        agentStarted(
          child: "s3", agent: "reviewer", kind: .claude, model: "claude-opus-4-6",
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

  func testWorkGroupRowViewSingleStepDetailUsesVerbAndSummaryWhileMultiStepUsesAgents() throws {
    enableSwiftUIAccessibility()
    let singleCases: [SingleStepDetailCase] = [
      SingleStepDetailCase(
        label: "単一委譲（起動）", entries: [agentStarted(child: "s2", agent: "plan")],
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

    let multiGroup = try unwrapWorkGroup(
      mapCommitted([
        .tool(tool("t1", kind: "read", output: "ok")),
        agentStarted(child: "s2", agent: "plan"),
      ]).first)
    let multiHeader = try renderWorkGroupHeaderLabel(multiGroup)
    XCTAssertTrue(multiHeader.contains("plan"), "複数ステップは委譲先エージェント一覧を併記する: \(multiHeader)")
    XCTAssertFalse(multiHeader.contains("委譲 · plan"), "複数ステップでは単一ステップ要約へ倒さない: \(multiHeader)")
  }

  func testASingleStepWithoutAReportedStatusAnnouncesItAndStaysExpandable() throws {
    enableSwiftUIAccessibility()
    let unknown = L10n.string(.harnessLogNoteUnknownStatus, .ja)
    let expand = L10n.string(.harnessWorkExpandHint, .ja)
    let collapse = L10n.string(.harnessWorkCollapseHint, .ja)
    let stopped = HarnessEntry.tool(tool("t1", kind: "execute", status: .unknown, output: "打ち切り"))
    let finished = HarnessEntry.tool(tool("t2", kind: "execute", output: "ok"))
    let cases = [
      StoppedStepCase(label: "1 件", entries: [stopped], isStopped: true),
      StoppedStepCase(
        label: "自動許可の記録を伴う 1 件", entries: [.autoApproved(title: "Bash"), stopped],
        isStopped: true),
      StoppedStepCase(label: "完了した 1 件", entries: [finished], isStopped: false),
      StoppedStepCase(label: "2 件", entries: [finished, stopped], isStopped: false),
    ]
    for item in cases {
      let group = try unwrapWorkGroup(mapCommitted(item.entries).first)
      for isOpen in [false, true] {
        var toggledIds: [String] = []
        let inspect: ([AXNode]) throws -> Void = { nodes in
          let button = try XCTUnwrap(nodes.first { $0.role == .button }, item.label)
          let spoken = [button.label, button.title].compactMap { $0 }.joined(separator: " ")
          XCTAssertEqual(spoken.contains(unknown), item.isStopped, "\(item.label): \(spoken)")
          XCTAssertEqual(
            button.help ?? "", item.isStopped ? (isOpen ? collapse : expand) : "", item.label)
          XCTAssertTrue(button.performPress(), item.label)
          XCTAssertEqual(toggledIds, [group.id], item.label)
        }
        try withWorkGroupRow(
          group, isLogExpanded: { isOpen && $0 == group.id },
          onToggle: { toggledIds.append($0) }, inspect: inspect)
      }
    }

    let bodyless = try unwrapWorkGroup(
      mapCommitted([.tool(tool("t1", kind: "execute", status: .unknown))]).first)
    try withWorkGroupRow(bodyless) { nodes in
      XCTAssertNil(nodes.first { $0.role == .button })
      XCTAssertTrue(nodes.contains { $0.label == unknown })
    }
  }

  private func assertDelegatedStepModelLabels(in buttons: [AXNode]) {
    let buttonLabels = buttons.map {
      [$0.label, $0.title].compactMap { $0 }.joined(separator: " ")
    }
    XCTAssertTrue(
      buttonLabels.contains { $0.contains("plan, reviewer") },
      "まとめ行見出しに初出順の委譲エージェント一覧を併記する: \(buttonLabels)")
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
    try withWorkGroupRow(group) { nodes in
      let headerButton = try XCTUnwrap(nodes.first { $0.role == .button })
      return [headerButton.label, headerButton.title].compactMap { $0 }.joined(separator: " ")
    }
  }

  private func withWorkGroupRow<Result>(
    _ group: HarnessWorkGroup,
    isLogExpanded: @escaping (String) -> Bool = { _ in false },
    onToggle: @escaping (String) -> Void = { _ in },
    inspect: ([AXNode]) throws -> Result
  ) throws -> Result {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 120),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = NSHostingView(
      rootView: HarnessWorkGroupRowView(
        group: group, fileLinks: Self.noFileLinks, isLogExpanded: isLogExpanded,
        onToggle: onToggle, onOpenSession: { _ in }
      )
      .frame(width: 640)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver()))
    defer { window.contentView = nil }
    return try inspect(accessibilityNodes(in: window))
  }
}
