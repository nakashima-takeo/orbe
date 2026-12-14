import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 実 `WindowController` における設定パレット開封時の 1 回非同期カタログ件数集計、
/// TopBar 歯車の固定ツールチップ不変、モデルキャッシュ配線、およびスキル詳細からの
/// 前面ライブハーネスタブ入力欄への前置挿入＋パレット閉鎖と非対象ガードを守る。
extension WindowControllerHarnessSettingsTests {
  private static let minimalLiveAdapterPython = """
    import json, sys
    for line in sys.stdin:
      msg = json.loads(line)
      m, mid = msg.get("method"), msg.get("id")
      if m == "initialize":
        print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
          "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
      elif m == "session/new":
        print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s-live",
          "configOptions":[\(HarnessTestSupport.defaultModeConfigOptionPython)]}}), flush=True)
      elif m == "session/prompt":
        print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn"}}), flush=True)
    """

  private func writeCatalogSkill(at dir: URL, name: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("---\nname: \(name)\ndescription: desc\n---\nbody\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  private func writeCatalogRole(at file: URL) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("---\ndescription: role\n---\nbody\n".utf8).write(to: file)
  }

  private func readAXValue(from object: NSObject, forKey key: String) -> Any? {
    guard object.responds(to: NSSelectorFromString(key)) else { return nil }
    return object.value(forKey: key)
  }

  private func findGearButtonLabel(in window: NSWindow) throws -> String? {
    let selector = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
    let previous =
      NSApp.responds(to: selector)
      ? ((NSApp.value(forKey: "accessibilityEnhancedUserInterface") as? Bool) ?? false) : false
    if NSApp.responds(to: selector) {
      NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
    }
    defer {
      if NSApp.responds(to: selector) {
        NSApp.setValue(previous, forKey: "accessibilityEnhancedUserInterface")
      }
    }
    flush(window)
    let root = try XCTUnwrap(window.contentView)
    var queue: [NSObject] = [root]
    var visited: Set<ObjectIdentifier> = []
    while !queue.isEmpty {
      let current = queue.removeFirst()
      guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
      let rawRole = readAXValue(from: current, forKey: "accessibilityRole")
      let role =
        (rawRole as? NSAccessibility.Role)
        ?? (rawRole as? String).map(NSAccessibility.Role.init)
      let label = readAXValue(from: current, forKey: "accessibilityLabel") as? String
      if role == .button, let label, label.contains("⌘,") {
        return label
      }
      if let children = readAXValue(from: current, forKey: "accessibilityChildren") as? [Any] {
        for child in children {
          if let obj = child as? NSObject { queue.append(obj) }
        }
      }
      if let view = current as? NSView {
        for subview in view.subviews { queue.append(subview) }
      }
    }
    return nil
  }

  /// `showSettingsPalette()` 開封時に非同期件数集計が 1 回起動して root 行補足へ反映され、
  /// TopBar 歯車の固定ツールチップ `設定 (⌘,)` は不変であり、モデルキャッシュが役割設定へ配線される。
  func testShowSettingsPaletteScansOnceKeepsFixedGearTooltipAndWiresModelCache() throws {
    let repo = try TempGitRepo(name: "wc-catalog-scan")
    try writeCatalogSkill(
      at: repo.dir.appendingPathComponent(".orbe/skills/check-skill"), name: "check-skill")
    try writeCatalogRole(at: repo.dir.appendingPathComponent(".orbe/roles/reviewer.md"))
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
        ])
    ).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))

    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.finalizeHarnessForTermination() }

    wc.harnessHubRegistry.updateModelCache(
      kind: .claude,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "claude-opus-4-6",
        options: [HarnessACPSelectOption(value: "claude-opus-4-6", name: "Claude Opus 4.6")]))

    wc.showSettingsPalette()
    let palette = try XCTUnwrap(wc.model.settingsPalette)
    let skillIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessSkills)))
    let roleIdx = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessRoles)))
    pumpMain(
      until: {
        palette.render.rows[skillIdx].detail == "未信頼 1"
          && palette.render.rows[roleIdx].detail == "未信頼 1"
      },
      "開封時非同期集計で root スキル・役割行へ未信頼 1 が反映される")

    // TopBar 歯車ツールチップは未信頼件数反映後も固定文言「設定 (⌘,)」のまま変わらない。
    let l10n = LocalizationStore(language: .ja)
    let statusView = StatusRowView(model: wc.model.statusModel)
      .frame(width: 600, height: Chrome.barHeight)
      .environment(\.localization, l10n)
    let statusWindow = OrbeWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: NSSize(width: 600, height: 60)),
      styleMask: [.borderless], backing: .buffered, defer: false)
    statusWindow.contentView = NSHostingView(rootView: statusView)
    holdUntilTestEnds(statusWindow)
    XCTAssertEqual(
      try findGearButtonLabel(in: statusWindow), "設定 (⌘,)",
      "TopBar 歯車ツールチップは固定文言のまま不変")

    // hubRegistry のモデルキャッシュが設定パレットのモデル選択面へ配線されている。
    palette.openSubpalette(.harnessRoles)
    palette.render.onTapSegment(1)
    let roleCtrl = try XCTUnwrap(palette.activeSubpalette as? HarnessRolesSubpaletteController)
    palette.render.selected = try XCTUnwrap(
      roleCtrl.assignmentListRows.firstIndex(of: .roleName("reviewer")))
    palette.render.onActivate()
    palette.render.selected = try XCTUnwrap(
      roleCtrl.assignmentEditRows.firstIndex(of: .cli(.claude)))
    palette.render.onActivate()
    palette.render.selected = try XCTUnwrap(roleCtrl.assignmentEditRows.firstIndex(of: .model))
    palette.render.onActivate()
    XCTAssertTrue(
      roleCtrl.modelPickerRows.contains(.cachedOption("claude-opus-4-6")),
      "hubRegistry キャッシュ候補がモデル選択面へ配線される")
  }

  /// 実 `WindowController` で前面ライブハーネスタブの入力欄へスキル詳細から `/<name> ` を前置挿入し
  /// パレットが自動で閉じること、および被上書きユーザー層・全面ブラウザ・端末タブ・非ライブでは挿入不可を検証する。
  func testSkillDetailInsertsIntoLiveHarnessComposerAndGuardsNonEligibleStates() throws {
    let repo = try TempGitRepo(name: "wc-skill-insert")
    try writeCatalogSkill(
      at: repo.dir.appendingPathComponent(".orbe/skills/deploy"), name: "deploy")
    try writeCatalogSkill(
      at: HomeFolder.url.appendingPathComponent("skills/deploy"), name: "deploy")
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
        ])
    ).write(to: workspacesFile())
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))

    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window)
    wc.browserView.reduceMotion = true
    defer {
      HarnessEngineTestSupport.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // リポジトリ deploy を事前信頼して有効・ユーザー層上書き状態にする。
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.root))
    let loaded = HarnessCatalogLoader.load(
      repositoryTarget: target, workspaceId: wc.current.id,
      config: wc.harnessRuntime.configStore.snapshot())
    let repoDigest = try XCTUnwrap(
      loaded.full.skills.first {
        $0.identity == HarnessSkillIdentity(name: "deploy", source: .repository)
      }?.digestSHA256)
    try wc.harnessRuntime.configStore.setTrust(
      scope: target.scope, kind: .skill, name: "deploy", digestSHA256: repoDigest)

    // ライブハーネスタブを起動して前面に置く。
    let live = try attachLiveHarnessTab(in: wc, window: window, cwd: repo.root)

    // 1. ライブ前面 + 有効リポジトリスキル詳細で Enter → 入力欄へ前置挿入＋パレット自動閉鎖。
    live.stream.composer.updateDraftFromUser("リリース確認")
    try openSkillDetailAndPressEnter(
      in: wc, identity: HarnessSkillIdentity(name: "deploy", source: .repository))
    XCTAssertEqual(live.stream.composer.draft, "/deploy リリース確認")
    XCTAssertEqual(wc.presentedOverlay, .none, "挿入成功で設定パレットが自動で閉じる")

    // 2. 非対象 4 状態（被上書きユーザー層・全面ブラウザ・端末タブ・非ライブ）では挿入も閉鎖も起きない。
    try verifyNonEligibleSkillInsertBlocked(
      wc: wc, tab: live.tab, body: live.body, stream: live.stream)
  }

  private struct LiveHarnessTabRef {
    let tab: WorkspaceTab
    let body: HarnessTabBody
    let stream: HarnessStreamModel
  }

  private func attachLiveHarnessTab(
    in wc: WindowController, window: OrbeWindowFake, cwd: String
  ) throws -> LiveHarnessTabRef {
    let script = try HarnessTestSupport.makePythonScript(
      named: "u11_live_insert.py", body: Self.minimalLiveAdapterPython)
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: cwd, selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    body.cancelResumeTask()
    let hub = try HarnessEngineTestSupport.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: cwd,
          workspaceId: wc.current.id, workspaceRootPath: cwd,
          launcher: { _ in HarnessAdapterCommand(executable: script) },
          store: wc.harnessConversationStore))
    }
    body.attachHub(hub)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      },
      timeout: HarnessEngineTestSupport.timeout)
    return LiveHarnessTabRef(tab: tab, body: body, stream: stream)
  }

  private func openSkillDetailAndPressEnter(
    in wc: WindowController, identity: HarnessSkillIdentity
  ) throws {
    wc.showSettingsPalette()
    let palette = try XCTUnwrap(wc.model.settingsPalette)
    palette.openSubpalette(.harnessSkills)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessSkillsSubpaletteController)
    palette.render.selected = try XCTUnwrap(ctrl.listRows.firstIndex(of: .skill(identity)))
    palette.render.onActivate()
    palette.render.onActivate()
  }

  private func verifyNonEligibleSkillInsertBlocked(
    wc: WindowController,
    tab: WorkspaceTab,
    body: HarnessTabBody,
    stream: HarnessStreamModel
  ) throws {
    let repoDeploy = HarnessSkillIdentity(name: "deploy", source: .repository)
    let userDeploy = HarnessSkillIdentity(name: "deploy", source: .user)
    stream.composer.updateDraftFromUser("元の下書き")

    // 上書きされ非実効のユーザー層スキル
    try openSkillDetailAndPressEnter(in: wc, identity: userDeploy)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "被上書きユーザー層では閉じない")
    XCTAssertEqual(stream.composer.draft, "元の下書き")
    wc.dismissPalette()

    // 全面ブラウザ表示中
    wc.setBrowserMode(.full, animated: false, focusingBrowser: true)
    try openSkillDetailAndPressEnter(in: wc, identity: repoDeploy)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "全面ブラウザ中は挿入・閉鎖しない")
    XCTAssertEqual(stream.composer.draft, "元の下書き")
    wc.dismissPalette()
    wc.setBrowserMode(.closed, animated: false, focusingBrowser: false)

    // 非ハーネス端末タブ前面
    wc.select(.tab(wc.current.tabs[0]))
    try openSkillDetailAndPressEnter(in: wc, identity: repoDeploy)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "端末タブ前面では挿入・閉鎖しない")
    wc.dismissPalette()

    // 非ライブ（.failed）ハーネスタブ前面
    wc.select(.tab(tab))
    body.binding = .failed("disconnected")
    try openSkillDetailAndPressEnter(in: wc, identity: repoDeploy)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "非ライブハーネスでは挿入・閉鎖しない")
    XCTAssertEqual(stream.composer.draft, "元の下書き")
    wc.dismissPalette()
  }
}
