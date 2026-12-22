import AppKit
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `Ghostty.handleAction(GHOSTTY_ACTION_OPEN_URL)` が端末のリンクを `UntrustedLink` 判定・`UntrustedLinkAlert` シート提示へ
/// 繋ぐ実配線を守る。
///
/// 壊れると何が起きるか。端末出力の不可視文字入り URL や独自スキームが、警告シートを出さずに素通りする。
final class OpenURLTests: OrbeTestCase {
  /// `Ghostty.handleAction(OPEN_URL, kind: .osc8)` が不可視文字入り HTTP URL でブロックシート、
  /// 独自スキーム URL で確認シートを該当 `SurfaceView` のウィンドウへ提示する実配線を守る。
  @MainActor
  func testHandleOpenURLOSC8PresentsBlockAndConfirmSheets() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let dir = TestScratch.caseDir.appendingPathComponent("open-url-e2e", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir.path, activeTab: 0,
          tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let window = OrbeWindowFake()
    let wc = WindowController(window: window)
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()
    let surface = try XCTUnwrap(wc.activeTab?.surface)
    let surfacePtr = try XCTUnwrap(surface.surfacePtr)

    // 1. 不可視文字（Bidi 制御文字）入り OSC 8 HTTP URL はブロックシートを提示する。
    let spoofed = "http://example.com/\u{202E}evil"
    XCTAssertTrue(
      dispatchOpenURL(spoofed, kind: GHOSTTY_ACTION_OPEN_URL_KIND_OSC8, surface: surfacePtr))
    pumpMain(until: { window.attachedSheet != nil }, timeout: 5, "不可視文字入り OSC 8 URL でブロックシートを提示する")
    let blockSheet = try XCTUnwrap(window.attachedSheet)
    let blockLabels = collectLabels(in: blockSheet.contentView)
    XCTAssertTrue(blockLabels.contains(L10n.string(.linkBlockedTitle, .ja)))
    XCTAssertTrue(blockLabels.contains(L10n.string(.linkBlockedUnsafeCharacters, .ja)))
    window.endSheet(blockSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertNil(window.attachedSheet)

    // 2. 独自スキームの OSC 8 URL は端末用タイトルの確認シートを提示する（キャンセル応答で外部アプリは起動しない）。
    XCTAssertTrue(
      dispatchOpenURL(
        "vscode://file/tmp/a", kind: GHOSTTY_ACTION_OPEN_URL_KIND_OSC8, surface: surfacePtr))
    pumpMain(until: { window.attachedSheet != nil }, timeout: 5, "独自スキーム OSC 8 URL で確認シートを提示する")
    let confirmSheet = try XCTUnwrap(window.attachedSheet)
    let confirmLabels = collectLabels(in: confirmSheet.contentView)
    XCTAssertTrue(
      confirmLabels.contains(L10n.string(.linkConfirmTitle, .ja)),
      "端末 OSC 8 の確認シートは端末用タイトルを維持する: \(confirmLabels)")
    window.endSheet(confirmSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertNil(window.attachedSheet)
  }

  @MainActor
  private func collectLabels(in root: NSView?) -> [String] {
    guard let root else { return [] }
    var out: [String] = []
    if let field = root as? NSTextField, !field.stringValue.isEmpty {
      out.append(field.stringValue)
    }
    for sub in root.subviews { out.append(contentsOf: collectLabels(in: sub)) }
    return out
  }

  private func dispatchOpenURL(
    _ raw: String, kind: ghostty_action_open_url_kind_e, surface: ghostty_surface_t
  ) -> Bool {
    raw.withCString { ptr in
      var target = ghostty_target_s()
      target.tag = GHOSTTY_TARGET_SURFACE
      target.target.surface = surface
      var action = ghostty_action_s()
      action.tag = GHOSTTY_ACTION_OPEN_URL
      action.action.open_url = ghostty_action_open_url_s(
        kind: kind, url: ptr, len: UInt(raw.utf8.count))
      return Ghostty.shared.handleAction(nil, target, action)
    }
  }
}
