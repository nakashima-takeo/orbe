import XCTest

@testable import Orbe

extension WindowControllerWorkspaceTests {

  private func restoreTabbedWorkspace() -> WindowController {
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: "/private/tmp/ws-root", activeTab: 0,
            tabs: [TabState(cwd: "/private/tmp", agent: nil, explicitTitle: nil)])
        ]))
    return WindowController()
  }

  func testTypedNameOpensCreateFormUnlinkedAtHome() throws {
    let wc = restoreTabbedWorkspace()
    wc.showWorkspacePalette()
    let palette = try XCTUnwrap(wc.model.workspacePalette)
    palette.render.query = "zzz-check"
    palette.render.onQueryChange()
    palette.render.onActivate()

    XCTAssertEqual(wc.presentedOverlay, .workspaceCreate, "作成フォームへ遷移する")
    let form = try XCTUnwrap(wc.model.workspaceCreate)
    XCTAssertEqual(form.curName, "zzz-check", "打った文字列を名前として引き継ぐ")
    XCTAssertFalse(form.linked, "引き継いだ名前はリンク解除で始まる（再リンクまで残る）")
    XCTAssertEqual(form.path, "~", "パス既定はホーム（アクティブタブの cwd でも rootPath でもない）")
    XCTAssertEqual(form.cloneDir, "~", "clone 先の親もホーム")
    form.relink()
    XCTAssertEqual(
      form.curName, (NSHomeDirectory() as NSString).lastPathComponent,
      "パスに追従する名前は、`~` を展開したパスの末尾のフォルダ名")
  }
}
