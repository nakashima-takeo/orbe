import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessInquiryDockTests {
  func testPermissionPresentationHeadingsSupplementaryTitleAndContentBounds() {
    assertPermissionHeadingMappings()
    assertPermissionSupplementaryTitleDedupAndFailOpen()
    assertPermissionSupplementaryTitleOmitsOnlyFullyShownCommand()

    XCTAssertEqual(HarnessPermissionPresentation.diffSectionPath(for: ""), "Diff")
    XCTAssertEqual(
      HarnessPermissionPresentation.diffSectionPath(for: "Sources/Foo.swift"), "Sources/Foo.swift")
  }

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
    dock.confirmGuard.monotonicNow = { clock }

    hub.submitHuman("start-esc-priority")
    pumpMain(
      until: { dock.activeInquiry?.permissionTitle == "case-both" },
      timeout: Support.timeout, "1 件目（両方の拒否あり）到着")
    clock += 0.5
    dock.handleDockEscape()

    pumpMain(
      until: { dock.activeInquiry?.permissionTitle == "case-always-only" },
      timeout: Support.timeout, "2 件目（rejectAlways のみ）到着")
    clock += 0.5
    dock.handleDockEscape()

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

  func testPermissionDockPreviewJsonToggleDiffStatsAndEmptyOptionsInterrupt() throws {
    enableSwiftUIAccessibility()
    try verifyPermissionPreviewDiffStatsAndJsonToggle()
    try verifyPermissionPreviewNoMaterialAlwaysShowsRawInput()
    try verifyEmptyPermissionOptionsInterruptButtonCancelsRealHub()
  }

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
        toolCallId: "t", title: "T", kind: item.kind, options: [],
        materials: HarnessPermissionMaterials(content: item.content))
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

    let emptyPerm = HarnessPermissionInquiry(toolCallId: "t", title: "   ", options: [])
    XCTAssertNil(HarnessPermissionPresentation.supplementaryTitle(for: emptyPerm))
    let noMat = HarnessPermissionInquiry(
      toolCallId: "t", title: "echo\u{001B}]0;x\u{0007}ok", kind: "execute", options: [])
    XCTAssertEqual(
      HarnessPermissionPresentation.supplementaryTitle(for: noMat),
      "echo\\u{001B}]0;x\\u{0007}ok")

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
        toolCallId: "t", title: item.title, kind: item.kind, options: [],
        materials: HarnessPermissionMaterials(content: item.blocks))
      XCTAssertNil(
        HarnessPermissionPresentation.supplementaryTitle(for: perm),
        "重複タイトル '\(item.title)' はプレビュー先頭へ重複表示しない")
    }

    for (title, kind, blocks) in [
      ("switch_mode", "switch_mode", [text]), ("Delete", "delete", [diff]),
      ("Fetch", "fetch", [diff]), ("Read", "read", [diff]), ("Search", "search", [diff]),
      ("Sub/Foo.swift", "edit", [diff]), ("設定ファイルを更新", "edit", [diff]),
      ("git status", "edit", [text]),
    ] {
      let perm = HarnessPermissionInquiry(
        toolCallId: "t", title: title, kind: kind, options: [],
        materials: HarnessPermissionMaterials(content: blocks))
      XCTAssertEqual(
        HarnessPermissionPresentation.supplementaryTitle(for: perm), title,
        "非重複タイトル '\(title)' (kind=\(kind)) は fail-open で保持する")
    }
  }

  private func assertPermissionSupplementaryTitleOmitsOnlyFullyShownCommand() {
    func supplementaryTitle(title: String, command: String) -> String? {
      let limit = HarnessTextSanitizer.maxToolTitleLimit
      return HarnessPermissionPresentation.supplementaryTitle(
        for: HarnessPermissionInquiry(
          toolCallId: "t",
          title: HarnessTextSanitizer.sanitizeApprovalSingleLine(title, limit: limit),
          kind: "execute", options: [],
          materials: HarnessPermissionMaterials(command: command)))
    }
    XCTAssertNil(supplementaryTitle(title: "swift test", command: "swift test"))
    let multiline = "swift build &&\n\tswift test"
    XCTAssertNil(supplementaryTitle(title: multiline, command: multiline))
    for blank in ["", "  "] {
      let spaced = "ls\n\(blank)\nswift test"
      XCTAssertEqual(
        supplementaryTitle(title: spaced, command: spaced),
        "ls\\u{000A}\(blank)\\u{000A}swift test", "空行の先に続きがあることを、題名で示す")
    }
    let long = String(repeating: "x", count: 600)
    XCTAssertEqual(
      supplementaryTitle(title: long, command: long), String(repeating: "x", count: 499) + "…")
    XCTAssertEqual(supplementaryTitle(title: "ls", command: "/bin/zsh -lc 'ls'"), "ls")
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

  func permissionInquiry(
    id: String, title: String, kind: String, materials: HarnessPermissionMaterials
  ) -> HarnessInquiry {
    HarnessInquiry(
      id: id, sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "t-ui", title: title, kind: kind,
          options: [HarnessACPPermissionOption(optionId: "a", name: "Allow", kind: .allowOnce)],
          materials: materials)))
  }

  private func verifyPermissionPreviewDiffStatsAndJsonToggle() throws {
    let materials = HarnessPermissionMaterials(
      content: [
        .diff(
          path: "Sources/App.swift", oldText: "old1\nsame\n", newText: "new1\nnew2\nsame\n")
      ],
      rawInput: .object(["path": .string("Sources/App.swift"), "mode": .string("write")]))
    let rawJSON = try XCTUnwrap(materials.arguments?.text)
    let window = mountPreviewDockWindow(inquiries: [
      permissionInquiry(id: "p-ui-diff", title: "App.swift", kind: "edit", materials: materials)
    ])
    defer { window.contentView = nil }

    let initialTexts = try accessibilityStaticTexts(in: window)
    XCTAssertTrue(initialTexts.contains("+2"), "差分は追加行数 +2 を表示する")
    XCTAssertTrue(initialTexts.contains("−1"), "差分は削除行数 −1 を表示する")
    XCTAssertFalse(initialTexts.contains(rawJSON), "確認材料あり時は既定で引数を折りたたむ")

    let showLabel = L10n.string(.harnessInquiryShowRawInput, .ja)
    let hideLabel = L10n.string(.harnessInquiryHideRawInput, .ja)
    let showButton = try XCTUnwrap(
      findButton(titled: showLabel, in: try accessibilityNodes(in: window)),
      "確認材料と引数がある時は JSON トグルを表示する")
    XCTAssertTrue(showButton.performPress())
    XCTAssertTrue(
      try accessibilityStaticTexts(in: window).contains(rawJSON), "JSON トグル押下で引数を展開する")

    let hideButton = try XCTUnwrap(
      findButton(titled: hideLabel, in: try accessibilityNodes(in: window)),
      "展開後はトグル文言が「JSON を隠す」へ切り替わる")
    XCTAssertTrue(hideButton.performPress())
    XCTAssertFalse(
      try accessibilityStaticTexts(in: window).contains(rawJSON), "再押下で引数を折りたたむ")

    let truncated = HarnessPermissionMaterials(content: [
      .diff(
        path: "Sources/Big.swift", oldText: nil,
        newText: (1...450).map { "line-\($0)\n" }.joined())
    ])
    let truncatedWindow = mountPreviewDockWindow(inquiries: [
      permissionInquiry(id: "p-ui-big", title: "Big.swift", kind: "edit", materials: truncated)
    ])
    defer { truncatedWindow.contentView = nil }
    let truncatedTexts = try accessibilityStaticTexts(in: truncatedWindow)
    XCTAssertTrue(truncatedTexts.contains("+450"), "省略した差分も、省略する前の行数を表示する")
    XCTAssertTrue(
      truncatedTexts.contains(L10n.format(.harnessDiffTruncatedPreviewOther, .ja, 50)),
      "省略した行の数を表示する")
  }

  private func verifyPermissionPreviewNoMaterialAlwaysShowsRawInput() throws {
    let materials = HarnessPermissionMaterials(rawInput: .object(["url": .string("example")]))
    let rawJSON = try XCTUnwrap(materials.arguments?.text)
    let window = mountPreviewDockWindow(inquiries: [
      permissionInquiry(id: "p-ui-raw", title: "Fetch page", kind: "fetch", materials: materials)
    ])
    defer { window.contentView = nil }

    let texts = try accessibilityStaticTexts(in: window)
    XCTAssertTrue(texts.contains(rawJSON), "確認材料なし時は引数を常時展開する")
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
    stream.inquiryDock.confirmGuard.monotonicNow = { clock }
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
