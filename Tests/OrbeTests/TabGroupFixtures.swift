import Foundation

@testable import Orbe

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
