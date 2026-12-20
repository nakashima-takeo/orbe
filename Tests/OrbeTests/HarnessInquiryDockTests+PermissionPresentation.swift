import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 権限申請プレゼンテーション純関数（自然文見出し・非重複 `permission.title`・確認材料フィルタ・空パスフォールバック）、
/// 許可確認カード `.dock` の `Esc` 3 段解決順（`rejectOnce` → `rejectAlways` → 一括中断）、
/// および許可確認カード UI 境界（diff 統計・`JSON` トグル開閉 vs 材料なし常時展開・0 件時「中断」ボタン）を守る。
///
/// 壊れると何が起きるか。生の種別タグが露出したり、確認材料に無いコマンド情報が欠落したりする。
/// 許可カードの `Esc` で誤った拒否種別が送られるか、拒否選択肢のない要求をキーボードで中断できなくなる。
/// 引数 JSON を確認できない、または選択肢 0 件の許可要求から中断できなくなる。
extension HarnessInquiryDockTests {
  /// `HarnessPermissionPresentation` の自然文見出し 9 種・`visibleContent` 空白除外・
  /// `supplementaryTitle` の重複抑止 5 条件と fail-open 保持・空パスフォールバック・実行種別判定を守る。
  func testPermissionPresentationHeadingsSupplementaryTitleAndContentBounds() {
    assertPermissionHeadingMappings()
    assertPermissionSupplementaryTitleDedupAndFailOpen()

    let mixed = HarnessPermissionInquiry(
      toolCallId: "t-vis", title: "Run", kind: "EXECUTE",
      options: [],
      content: [
        .text("   \n\t  "),
        .diff(path: "Sources/A.swift", oldText: "a", newText: "b"),
        .text("echo hi"),
      ])
    let visible = HarnessPermissionPresentation.visibleContent(for: mixed)
    XCTAssertEqual(visible.count, 2, "空白のみの .text は確認材料から除外し .diff と非空 .text を残す")
    XCTAssertTrue(HarnessPermissionPresentation.isCommandExecution(for: mixed))
    XCTAssertFalse(
      HarnessPermissionPresentation.isCommandExecution(
        for: HarnessPermissionInquiry(toolCallId: "t-e", title: "Edit", kind: "edit", options: [])))
    XCTAssertEqual(HarnessPermissionPresentation.diffSectionPath(for: ""), "Diff")
    XCTAssertEqual(
      HarnessPermissionPresentation.diffSectionPath(for: "   "), "\\u{0020}\\u{0020}\\u{0020}",
      "空白のみのパスは偽装防止のため \\u{0020} として可視化する")
    XCTAssertEqual(
      HarnessPermissionPresentation.diffSectionPath(for: "Sources/Foo.swift"), "Sources/Foo.swift")
  }

  /// 許可確認カード `.dock` の `Esc` は 350ms 経過後に `rejectOnce` → `rejectAlways` → 一括中断の
  /// 優先順で解決することを実 `HarnessHub` と Python ACP スタブの送信 `optionId` で検証する。
  func testPermissionDockEscapePriorityRejectOnceThenRejectAlwaysThenInterrupt() throws {
    let answerLog = TestScratch.caseDir.appendingPathComponent("perm-esc-priority.log").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "u1_perm_esc_priority.py",
      body: Self.escapePriorityPermissionPython(answerLogPath: answerLog))
    let env = try makeLiveStream(launcher: { _ in HarnessAdapterCommand(executable: script) })
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    let dock = stream.inquiryDock
    var clock: TimeInterval = 3_000
    dock.monotonicNow = { clock }

    // 1. rejectAlways が先・rejectOnce が後に並んでも Esc は rejectOnce を優先送信する。
    hub.submitHuman("start-esc-priority")
    pumpMain(
      until: { dock.activeInquiry?.permissionTitle == "case-both" },
      timeout: Support.timeout, "1 件目（両方の拒否あり）到着")
    clock += 0.5
    dock.handleDockEscape()

    // 2. rejectOnce 無し・rejectAlways あり → Esc は rejectAlways を送信する。
    pumpMain(
      until: { dock.activeInquiry?.permissionTitle == "case-always-only" },
      timeout: Support.timeout, "2 件目（rejectAlways のみ）到着")
    clock += 0.5
    dock.handleDockEscape()

    // 3. 拒否選択肢なし（allowOnce のみ）→ Esc は会話の一括中断へフォールバックする。
    pumpMain(
      until: { dock.activeInquiry?.permissionTitle == "case-no-reject" },
      timeout: Support.timeout, "3 件目（拒否なし）到着")
    clock += 0.5
    dock.handleDockEscape()
    pumpMain(
      until: {
        hub.inquiries.isEmpty && !hub.hasRunningTurn
          && hub.entries(forSession: "s1").contains {
            if case .outcome(.cancelled) = $0 { true } else { false }
          }
      },
      timeout: Support.timeout, "拒否選択肢が無い許可の Esc は会話を一括中断し中断結果を記録する")

    let lines = try String(contentsOfFile: answerLog, encoding: .utf8)
      .split(separator: "\n").map(String.init)
    XCTAssertEqual(
      lines, ["opt_reject_once", "opt_reject_always"],
      "1 件目は rejectOnce、2 件目は rejectAlways を送り、3 件目は許可回答せず一括中断する")
  }

  /// 許可確認カード UI で、確認材料あり時は diff 統計 `+N −M` と `JSON` トグルによる `rawInput` 開閉、
  /// 確認材料なし時は `rawInput` の常時展開、選択肢 0 件時は「中断」ボタン押下での会話中断を守る。
  func testPermissionDockPreviewJsonToggleDiffStatsAndEmptyOptionsInterrupt() throws {
    enableSwiftUIAccessibility()
    try verifyPermissionPreviewDiffStatsAndJsonToggle()
    try verifyPermissionPreviewNoMaterialAlwaysShowsRawInput()
    try verifyEmptyPermissionOptionsInterruptButtonCancelsRealHub()
  }

  // MARK: - Helpers

  private func assertPermissionHeadingMappings() {
    struct HeadingCase {
      let kind: String?
      let content: [HarnessACPToolContent]
      let expected: L10nKey
    }
    let diff = HarnessACPToolContent.diff(path: "a.swift", oldText: "1\n", newText: "2\n")
    let cases: [HeadingCase] = [
      .init(kind: "EXECUTE", content: [diff], expected: .harnessPermissionHeadingEditAndExecute),
      .init(kind: "edit", content: [], expected: .harnessPermissionHeadingEdit),
      .init(kind: nil, content: [diff], expected: .harnessPermissionHeadingEdit),
      .init(kind: "delete", content: [diff], expected: .harnessPermissionHeadingEdit),
      .init(kind: "execute", content: [], expected: .harnessPermissionHeadingExecute),
      .init(kind: "delete", content: [], expected: .harnessPermissionHeadingDelete),
      .init(kind: "move", content: [], expected: .harnessPermissionHeadingMove),
      .init(kind: "read", content: [], expected: .harnessPermissionHeadingRead),
      .init(kind: "search", content: [], expected: .harnessPermissionHeadingSearch),
      .init(kind: "fetch", content: [], expected: .harnessPermissionHeadingFetch),
      .init(kind: "other", content: [], expected: .harnessPermissionHeadingGeneric),
      .init(kind: "unknown_kind", content: [], expected: .harnessPermissionHeadingGeneric),
      .init(kind: nil, content: [], expected: .harnessPermissionHeadingGeneric),
    ]
    for item in cases {
      let perm = HarnessPermissionInquiry(
        toolCallId: "t", title: "T", kind: item.kind, options: [], content: item.content)
      XCTAssertEqual(
        HarnessPermissionPresentation.headingKey(for: perm), item.expected,
        "kind=\(item.kind ?? "nil"), hasDiff=\(!item.content.isEmpty)")
    }
  }

  private func assertPermissionSupplementaryTitleDedupAndFailOpen() {
    struct DedupCase {
      let title: String
      let kind: String?
      let blocks: [HarnessACPToolContent]
    }
    let diff = HarnessACPToolContent.diff(path: "Sources/Sub/Foo.swift", oldText: "a", newText: "b")
    let text = HarnessACPToolContent.text("  ls -la  ")

    // 確認材料なし（または空白 .text のみ）では無害化したタイトルを常に保持し、ASCII 空白のみは nil。
    let emptyPerm = HarnessPermissionInquiry(toolCallId: "t", title: "   ", options: [])
    XCTAssertNil(
      HarnessPermissionPresentation.supplementaryTitle(for: emptyPerm, visibleContent: []))
    let noMat = HarnessPermissionInquiry(
      toolCallId: "t", title: "echo\u{001B}]0;x\u{0007}ok", kind: "execute", options: [])
    XCTAssertEqual(
      HarnessPermissionPresentation.supplementaryTitle(for: noMat, visibleContent: []),
      "echo\\u{001B}]0;x\\u{0007}ok")

    // 重複抑止 5 条件: "tool"・見出し反映 kind・displayVerb・.text 一致・.diff パス／末尾ファイル名一致。
    let dedupCases: [DedupCase] = [
      .init(title: "Tool", kind: "execute", blocks: [text]),
      .init(title: "Execute", kind: "execute", blocks: [text]),
      .init(title: "Delete", kind: "delete", blocks: [text]),
      .init(title: "Fetch", kind: "fetch", blocks: [text]),
      .init(title: "Read", kind: "read", blocks: [text]),
      .init(title: "Search", kind: "search", blocks: [text]),
      .init(title: "Bash", kind: "execute", blocks: [text]),
      .init(title: "Edit", kind: "other", blocks: [diff]),
      .init(title: "Edit", kind: "fetch", blocks: [diff]),
      .init(title: "Edit", kind: "read", blocks: [diff]),
      .init(title: "Edit", kind: "search", blocks: [diff]),
      .init(title: "ls -la", kind: "execute", blocks: [text]),
      .init(title: "Sources/Sub/Foo.swift", kind: "edit", blocks: [diff]),
      .init(title: "Foo.swift", kind: "edit", blocks: [diff]),
    ]
    for item in dedupCases {
      let perm = HarnessPermissionInquiry(
        toolCallId: "t", title: item.title, kind: item.kind, options: [], content: item.blocks)
      XCTAssertNil(
        HarnessPermissionPresentation.supplementaryTitle(for: perm, visibleContent: item.blocks),
        "重複タイトル '\(item.title)' はプレビュー先頭へ重複表示しない")
    }

    // fail-open 保持: 見出しへ反映されない未知 kind・hasDiff 時の delete/fetch/read/search・部分パス・固有説明・別コマンド。
    for (title, kind, blocks) in [
      ("switch_mode", "switch_mode", [text]), ("Delete", "delete", [diff]),
      ("Fetch", "fetch", [diff]), ("Read", "read", [diff]), ("Search", "search", [diff]),
      ("Sub/Foo.swift", "edit", [diff]), ("設定ファイルを更新", "edit", [diff]),
      ("git status", "edit", [text]),
    ] {
      let perm = HarnessPermissionInquiry(
        toolCallId: "t", title: title, kind: kind, options: [], content: blocks)
      XCTAssertEqual(
        HarnessPermissionPresentation.supplementaryTitle(for: perm, visibleContent: blocks), title,
        "非重複タイトル '\(title)' (kind=\(kind)) は fail-open で保持する")
    }
  }

  func mountPreviewDockWindow(
    inquiries: [HarnessInquiry],
    width: CGFloat = 700
  ) -> OrbeWindowFake {
    let stream = DesignSceneFixtures.makeLiveStreamModel(inquiries: inquiries, hasRunningTurn: true)
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessInquiryDockView(model: stream.inquiryDock, stream: stream)
        .frame(width: width)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    window.contentView = hosting
    return window
  }

  private func verifyPermissionPreviewDiffStatsAndJsonToggle() throws {
    let rawJSON = #"{"path":"Sources/App.swift","mode":"write"}"#
    let diffBlock = HarnessACPToolContent.diff(
      path: "Sources/App.swift", oldText: "old1\nsame\n", newText: "new1\nnew2\nsame\n")
    let makeInquiry: (String, Bool) -> HarnessInquiry = { id, truncated in
      HarnessInquiry(
        id: id, sessionId: "s1",
        kind: .permission(
          HarnessPermissionInquiry(
            toolCallId: "t-ui", title: "App.swift", kind: "edit",
            options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)],
            content: [diffBlock], contentTruncated: truncated, rawInput: rawJSON)))
    }
    let window = mountPreviewDockWindow(inquiries: [makeInquiry("p-ui-diff", false)])
    defer { window.contentView = nil }

    let initialTexts = try accessibilityStaticTexts(in: window)
    XCTAssertTrue(initialTexts.contains("+2"), "未切り詰め diff は追加行数 +2 を表示する")
    XCTAssertTrue(initialTexts.contains("−1"), "未切り詰め diff は削除行数 −1 を表示する")
    XCTAssertFalse(initialTexts.contains(rawJSON), "確認材料あり時は既定で rawInput を折りたたむ")

    let showLabel = L10n.string(.harnessInquiryShowRawInput, .ja)
    let hideLabel = L10n.string(.harnessInquiryHideRawInput, .ja)
    let showButton = try XCTUnwrap(
      findButton(titled: showLabel, in: try accessibilityNodes(in: window)),
      "確認材料あり＋rawInput あり時は JSON トグルを表示する")
    XCTAssertTrue(showButton.performPress())
    XCTAssertTrue(
      try accessibilityStaticTexts(in: window).contains(rawJSON), "JSON トグル押下で rawInput を展開する")

    let hideButton = try XCTUnwrap(
      findButton(titled: hideLabel, in: try accessibilityNodes(in: window)),
      "展開後はトグル文言が「JSON を隠す」へ切り替わる")
    XCTAssertTrue(hideButton.performPress())
    XCTAssertFalse(
      try accessibilityStaticTexts(in: window).contains(rawJSON), "再押下で rawInput を折りたたむ")

    // 対照: 切り詰め済み非空 diff では不正確な部分統計 (+2 / −1) を表示せず省略注記のみ出す。
    let truncWindow = mountPreviewDockWindow(inquiries: [makeInquiry("p-ui-diff-trunc", true)])
    defer { truncWindow.contentView = nil }
    let truncTexts = try accessibilityStaticTexts(in: truncWindow)
    XCTAssertFalse(truncTexts.contains("+2"), "切り詰め済み非空 diff では +N 統計を出さない")
    XCTAssertFalse(truncTexts.contains("−1"), "切り詰め済み非空 diff では −M 統計を出さない")
    XCTAssertTrue(
      truncTexts.contains(L10n.string(.harnessInquiryTruncatedContent, .ja)),
      "切り詰め済み diff では省略注記を表示する")
  }

  private func verifyPermissionPreviewNoMaterialAlwaysShowsRawInput() throws {
    let rawJSON = #"{"command":"pwd"}"#
    let inquiry = HarnessInquiry(
      id: "p-ui-raw-only", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t-raw", title: "Run command", kind: "execute",
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)],
          content: [], rawInput: rawJSON)))
    let window = mountPreviewDockWindow(inquiries: [inquiry])
    defer { window.contentView = nil }

    let texts = try accessibilityStaticTexts(in: window)
    XCTAssertTrue(texts.contains(rawJSON), "確認材料なし時は rawInput を常時展開する")
    XCTAssertNil(
      findButton(
        titled: L10n.string(.harnessInquiryShowRawInput, .ja),
        in: try accessibilityNodes(in: window)),
      "確認材料なし時は JSON トグルボタンを出さない")
  }

  private func verifyEmptyPermissionOptionsInterruptButtonCancelsRealHub() throws {
    let script = try HarnessTestSupport.makePythonScript(
      named: "u1_perm_empty_options.py", body: Self.emptyOptionsPermissionPython())
    let env = try makeLiveStream(launcher: { _ in HarnessAdapterCommand(executable: script) })
    let (hub, body, stream) = (env.hub, env.body, env.stream)
    defer {
      body.detachForClose()
      Support.shutdown(hub)
    }
    var clock: TimeInterval = 5_000
    stream.inquiryDock.monotonicNow = { clock }
    hub.submitHuman("start-empty-options")
    pumpMain(
      until: { stream.inquiryDock.activeInquiry?.isPermission == true }, timeout: Support.timeout)

    let (window, _) = try mountDockWindow(dock: stream.inquiryDock, stream: stream)
    defer {
      window.onFirstResponderChange = nil
      window.contentView = nil
    }
    let interruptTitle = L10n.string(.harnessInquiryInterrupt, .ja)
    let guardedButton = try XCTUnwrap(
      findButton(titled: interruptTitle, in: try accessibilityNodes(in: window)),
      "選択肢 0 件の許可カードでは「中断」ボタンを表示する")
    clock += 0.20
    XCTAssertTrue(guardedButton.performPress())
    XCTAssertEqual(hub.inquiries.count, 1, "出現直後 350ms 未満の中断ボタン押下はガードで抑止する")

    clock += 0.30
    let activeButton = try XCTUnwrap(
      findButton(titled: interruptTitle, in: try accessibilityNodes(in: window)))
    XCTAssertTrue(activeButton.performPress())
    pumpMain(
      until: { hub.inquiries.isEmpty && !hub.hasRunningTurn },
      timeout: Support.timeout, "350ms 経過後の「中断」ボタン押下で会話が一括中断される")
  }

  private static func escapePriorityPermissionPython(answerLogPath: String) -> String {
    """
    import json, sys
    log_path = \(HarnessEngineTests.jsonLiteral(answerLogPath))
    prompt_id = None
    def send(obj):
      print(json.dumps(obj), flush=True)
    for line in sys.stdin:
      msg = json.loads(line)
      m, mid = msg.get("method"), msg.get("id")
      if m == "initialize":
        send({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
          "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}})
      elif m == "session/new":
        mo = \(HarnessTestSupport.defaultModeConfigOptionPython)
        send({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1","configOptions":[mo]}})
      elif m == "session/prompt":
        prompt_id = mid
        send({"jsonrpc":"2.0","id":"p-both","method":"session/request_permission","params":{
          "sessionId":"s1","toolCall":{"toolCallId":"t1","title":"case-both","kind":"execute"},
          "options":[
            {"optionId":"opt_allow","name":"Allow","kind":"allow_once"},
            {"optionId":"opt_reject_always","name":"Reject Always","kind":"reject_always"},
            {"optionId":"opt_reject_once","name":"Reject Once","kind":"reject_once"}]}})
      elif mid == "p-both" and "result" in msg:
        open(log_path, "a").write(msg["result"]["outcome"]["optionId"] + "\\n")
        send({"jsonrpc":"2.0","id":"p-always","method":"session/request_permission","params":{
          "sessionId":"s1","toolCall":{"toolCallId":"t2","title":"case-always-only","kind":"execute"},
          "options":[
            {"optionId":"opt_allow","name":"Allow","kind":"allow_once"},
            {"optionId":"opt_reject_always","name":"Reject Always","kind":"reject_always"}]}})
      elif mid == "p-always" and "result" in msg:
        open(log_path, "a").write(msg["result"]["outcome"]["optionId"] + "\\n")
        send({"jsonrpc":"2.0","id":"p-none","method":"session/request_permission","params":{
          "sessionId":"s1","toolCall":{"toolCallId":"t3","title":"case-no-reject","kind":"execute"},
          "options":[{"optionId":"opt_allow","name":"Allow","kind":"allow_once"}]}})
      elif m == "session/cancel" and prompt_id is not None:
        send({"jsonrpc":"2.0","id":prompt_id,"result":{"stopReason":"cancelled"}})
        prompt_id = None
    """
  }

  private static func emptyOptionsPermissionPython() -> String {
    """
    import json, sys
    prompt_id = None
    def send(obj):
      print(json.dumps(obj), flush=True)
    for line in sys.stdin:
      msg = json.loads(line)
      m, mid = msg.get("method"), msg.get("id")
      if m == "initialize":
        send({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
          "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}})
      elif m == "session/new":
        mo = \(HarnessTestSupport.defaultModeConfigOptionPython)
        send({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1","configOptions":[mo]}})
      elif m == "session/prompt":
        prompt_id = mid
        send({"jsonrpc":"2.0","id":"p-empty","method":"session/request_permission","params":{
          "sessionId":"s1","toolCall":{"toolCallId":"t0","title":"empty-opts","kind":"execute"},
          "options":[]}})
      elif m == "session/cancel" and prompt_id is not None:
        send({"jsonrpc":"2.0","id":prompt_id,"result":{"stopReason":"cancelled"}})
        prompt_id = None
    """
  }
}

private extension HarnessInquiry {
  var permissionTitle: String? {
    if case .permission(let perm) = kind { return perm.title }
    return nil
  }
}
