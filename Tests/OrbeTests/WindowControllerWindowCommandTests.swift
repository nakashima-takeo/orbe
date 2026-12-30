import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerWindowCommandTests: OrbeTestCase {

  private func restoreSingleTab() throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    return WindowController()
  }

  func testWindowKeyCommandDispatchesWhenNoOverlay() throws {
    let wc = try restoreSingleTab()
    XCTAssertEqual(wc.presentedOverlay, .none, "前提: overlay 非表示")
    XCTAssertTrue(
      wc.handleWindowKeyCommand(.showWorktreePalette), "overlay 非表示なら横取りして true を返す")
    XCTAssertEqual(wc.presentedOverlay, .worktreePalette, "命令が dispatch され worktree パレットが開く")
  }

  func testWorktreeButtonOpensTheWorktreePaletteWithoutAddingATab() throws {
    let wc = try restoreSingleTab()
    let before = wc.current.tabs.count

    wc.statusModel.onOpenWorktreePalette()

    XCTAssertEqual(wc.presentedOverlay, .worktreePalette)
    XCTAssertEqual(wc.current.tabs.count, before, "素のシェルのタブは開かない")
  }

  func testCancelRenameWithoutAPaletteReturnsFocusToTheTerminalAtOnce() throws {
    let wc = try restoreSingleTab()
    let responder = { wc.window.firstResponder }
    XCTAssertTrue(waitUntil { responder() is SurfaceView }, "前提: 起動直後は端末が焦点を持つ")
    wc.beginTabRename()
    XCTAssertTrue(waitUntil { responder() is NSTextView }, "前提: 改名欄が焦点を持つ")
    wc.statusModel.onCancelRename()
    XCTAssertTrue(
      responder() is SurfaceView,
      "取消の中で、焦点を端末へ戻す。これが待たずに成り立たなくなれば、"
        + "testRenameBlurAfterOpeningAPaletteLeavesFocusOnThePalette の確かめる時点も成り立たない")
  }

  func testRenameBlurAfterOpeningAPaletteLeavesFocusOnThePalette() throws {
    let openers = [
      PaletteOpener(
        name: "連内「＋」", overlay: .tabAddMenu, receiver: { $0 is ChromeHostingView },
        open: { $0.statusModel.onOpenTabAddMenu() }),
      PaletteOpener(
        name: "worktree", overlay: .worktreePalette, receiver: { $0 is NSTextView },
        open: { $0.statusModel.onOpenWorktreePalette() }),
      PaletteOpener(
        name: "Attention", overlay: .attentionPalette, receiver: { $0 is ChromeHostingView },
        open: { $0.statusModel.onAttentionTap() }),
      PaletteOpener(
        name: "設定", overlay: .settingsPalette, receiver: { $0 is NSTextView },
        open: { $0.statusModel.onOpenSettings() }),
    ]
    for opener in openers {
      let name = opener.name
      let wc = try restoreSingleTab()
      let responder = { wc.window.firstResponder }
      XCTAssertTrue(waitUntil { responder() is SurfaceView }, "前提: \(name) 起動直後は端末が焦点を持つ")
      opener.open(wc)
      XCTAssertTrue(
        waitUntil { opener.receiver(responder()) },
        "前提: \(name) 改名していないときは、パレットの受け手が焦点を持つ（実際: \(String(describing: responder()))）")
      wc.dismissPalette()
      XCTAssertTrue(waitUntil { responder() is SurfaceView }, "前提: \(name) 閉じると端末へ戻る")

      wc.beginTabRename()
      XCTAssertTrue(waitUntil { responder() is NSTextView }, "前提: \(name) 改名欄が焦点を持つ")
      let renameField = (responder() as? NSTextView)?.delegate.map(ObjectIdentifier.init)
      opener.open(wc)
      XCTAssertEqual(wc.presentedOverlay, opener.overlay, "前提: \(name) でパレットが開いた")
      let onPalette = {
        opener.receiver(responder())
          && (responder() as? NSTextView)?.delegate.map(ObjectIdentifier.init) != renameField
      }
      XCTAssertTrue(waitUntil { onPalette() }, "前提: \(name) パレットが焦点を取った")
      wc.statusModel.onCancelRename()
      XCTAssertFalse(responder() is SurfaceView, "\(name): 取消の中で、焦点を端末へ戻さない")

      XCTAssertTrue(
        holds(for: 0.3) { onPalette() && !(responder() is SurfaceView) },
        "\(name): 取消の後も、改名していないときと同じパレットの受け手が焦点を持ち続ける"
          + "（実際: \(String(describing: responder()))）")
      wc.dismissPalette()
    }
  }

  func testWindowKeyCommandInertWhileOverlayShowing() throws {
    let wc = try restoreSingleTab()
    wc.showWorkspaceCreate(name: nil)
    XCTAssertNotEqual(wc.presentedOverlay, .none, "前提: overlay 表示中")
    XCTAssertFalse(
      wc.handleWindowKeyCommand(.showWorktreePalette), "overlay 表示中は横取りせず false を返す")
    XCTAssertEqual(wc.presentedOverlay, .workspaceCreate, "命令は dispatch されない（暴発防止）")
  }

  func testWindowKeyCommandInertWhileRenaming() throws {
    let wc = try restoreSingleTab()
    wc.beginTabRename()
    XCTAssertEqual(wc.presentedOverlay, .none, "前提: 改名は overlay を出さない")
    XCTAssertNotNil(wc.statusModel.editingIndex, "前提: 改名編集中")
    XCTAssertFalse(
      wc.handleWindowKeyCommand(.showWorktreePalette), "改名編集中は横取りせず false を返す")
    XCTAssertEqual(wc.presentedOverlay, .none, "命令は dispatch されない（暴発防止）")
  }

  func testAttentionToggleInertWhileHelpOrModalShowing() throws {
    let wc = try restoreSingleTab()
    for overlay in [AppShellModel.Overlay.languageSelect, .onboarding, .updateChanges] {
      wc.model.overlay = overlay
      wc.toggleAttentionPalette()
      XCTAssertEqual(wc.presentedOverlay, overlay, "\(overlay) の間の ⌘⌘ は no-op")
    }
    wc.model.overlay = .none

    wc.showHelp()
    XCTAssertEqual(wc.presentedOverlay, .help, "前提: ヘルプ表示中")
    wc.toggleAttentionPalette()
    XCTAssertEqual(wc.presentedOverlay, .help, "ヘルプ表示中の ⌘⌘ は no-op（ヘルプが残る）")

    wc.dismissHelp()
    wc.showWorkspacePalette()
    wc.toggleAttentionPalette()
    XCTAssertEqual(wc.presentedOverlay, .attentionPalette, "他パレット表示中は差し替わる")
    wc.toggleAttentionPalette()
    XCTAssertEqual(wc.presentedOverlay, .none, "再打鍵で閉じる（トグル）")
  }

  func testBeginTabRenameSeedsEditingState() throws {
    let wc = try restoreSingleTab()
    let token = wc.statusModel.editFocusToken
    let display = wc.current.tabs[0].displayTitle(workspaceRoot: wc.current.rootPath)
    wc.beginTabRename()
    XCTAssertEqual(
      wc.statusModel.editingIndex, wc.store.screen.selectedTabIndex(in: wc.current),
      "編集 index は active タブ")
    XCTAssertEqual(wc.statusModel.editingText, display, "編集テキストは現在の表示名でプリフィル")
    XCTAssertEqual(wc.statusModel.editFocusToken, token &+ 1, "focus トークンが前進")
  }

  func testCommitRenameTrimsAndClearsEditing() throws {
    let wc = try restoreSingleTab()
    wc.beginTabRename()
    wc.statusModel.onCommitRename("  Build  ")
    XCTAssertEqual(wc.current.tabs[0].explicitTitle, "Build", "前後空白は trim して確定")
    XCTAssertNil(wc.statusModel.editingIndex, "確定で編集を畳む")
  }

  func testCommitEmptyRenameClearsExplicitTitle() throws {
    let wc = try restoreSingleTab()
    wc.current.tabs[0].explicitTitle = "Old"
    wc.beginTabRename()
    wc.statusModel.onCommitRename("   ")
    XCTAssertNil(wc.current.tabs[0].explicitTitle, "空確定は明示名を解除（派生名へ戻す）")
    XCTAssertNil(wc.statusModel.editingIndex, "確定で編集を畳む")
  }

  func testCancelRenameClearsEditingOnly() throws {
    let wc = try restoreSingleTab()
    wc.current.tabs[0].explicitTitle = "Keep"
    wc.beginTabRename()
    wc.statusModel.onCancelRename()
    XCTAssertNil(wc.statusModel.editingIndex, "取消で編集を畳む")
    XCTAssertEqual(wc.current.tabs[0].explicitTitle, "Keep", "取消は明示名を変えない")
  }

  private struct PaletteOpener {
    let name: String
    let overlay: AppShellModel.Overlay
    let receiver: (NSResponder?) -> Bool
    let open: (WindowController) -> Void
  }
}
