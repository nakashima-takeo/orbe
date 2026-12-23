import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension TabGroup {
  /// この連だけを相手に改名する（製品では、ウィンドウが全連を相手に行う）。
  @MainActor
  func rename(_ url: URL, to name: String) -> Bool {
    let move = PathMove(renaming: url.path, to: name)
    guard let plan = plan(move), (try? RootFiles.move(move)) != nil else { return false }
    apply(plan, of: move)
    return true
  }
}

extension OrbeTestCase {
  /// 大文字と小文字だけが違う名前が同じ項目を指すボリュームでしか起きないことを確かめるテストは、先頭でこれを呼ぶ。区別する
  /// ボリュームでは飛ばす。
  func requireCaseInsensitiveVolume() throws {
    let volume = try TestScratch.caseDir.resourceValues(
      forKeys: [.volumeSupportsCaseSensitiveNamesKey])
    try XCTSkipIf(
      volume.volumeSupportsCaseSensitiveNames == true, "大文字と小文字を区別するボリューム")
  }
}

/// 連を問わないテストのタブ。自分だけの連に属する。同じ連のタブを並べるテストは `WorkspaceTab(cwd:group:)` に同じ連を渡す。
extension WorkspaceTab {
  var terminal: SurfaceScrollView? { terminalBody?.terminal }
  var surface: SurfaceView? { terminalBody?.surface }

  /// 端末をその連の器に差して見せる（器を窓に付ければ surface が生まれる）。
  static func alone(cwd: String, editorSurfaces: EditorSurfaces = .shared) -> WorkspaceTab {
    let group = TabGroup(key: GitWorktreeRoot.root(of: cwd), editorSurfaces: editorSurfaces)
    let tab = WorkspaceTab(cwd: cwd, group: group)
    group.view.add(face: tab.tabFace)
    group.view.show(face: tab.tabFace)
    return tab
  }

  /// ハーネスタブをその連の器に差して見せる。
  static func aloneHarness(
    cwd: String,
    conversationId: UUID = UUID(),
    binding: HarnessTabBinding = .fresh(),
    explicitTitle: String? = nil,
    conversationTitle: String? = nil,
    editorSurfaces: EditorSurfaces = .shared
  ) -> WorkspaceTab {
    let group = TabGroup(key: GitWorktreeRoot.root(of: cwd), editorSurfaces: editorSurfaces)
    let tab = WorkspaceTab(
      harnessConversationId: conversationId,
      cwd: cwd,
      group: group,
      binding: binding,
      explicitTitle: explicitTitle,
      conversationTitle: conversationTitle
    )
    group.view.add(face: tab.tabFace)
    group.view.show(face: tab.tabFace)
    return tab
  }

  /// 休眠のまま。端末は器に差さない（器に入るのは起きたタブの面だけ）。
  static func alone(restoring state: TabState, resumeSpawn: @escaping ResumeSpawn) -> WorkspaceTab {
    WorkspaceTab(
      restoringTerminalCwd: state.cwd,
      agent: state.agent,
      explicitTitle: state.explicitTitle,
      group: TabGroup(key: GitWorktreeRoot.root(of: state.cwd)),
      resumeSpawn: resumeSpawn)
  }
}
