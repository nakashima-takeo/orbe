import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension TabGroup {
  @MainActor
  func rename(_ url: URL, to name: String) -> Bool {
    let move = PathMove(renaming: url.path, to: name)
    guard let plan = plan(move), (try? RootFiles.move(move)) != nil else { return false }
    apply(plan, of: move)
    return true
  }
}

extension OrbeTestCase {
  func requireCaseInsensitiveVolume() throws {
    let volume = try TestScratch.caseDir.resourceValues(
      forKeys: [.volumeSupportsCaseSensitiveNamesKey])
    try XCTSkipIf(
      volume.volumeSupportsCaseSensitiveNames == true, "大文字と小文字を区別するボリューム")
  }
}

struct LoneTab {
  let tab: WorkspaceTab
  var faces: TabGroup { tab.group }

  init(cwd: String, editorSurfaces: EditorSurfaces = .shared) {
    tab = .alone(cwd: cwd, editorSurfaces: editorSurfaces)
  }
}

extension WindowController {
  func faces(of group: TabGroup) -> TabGroup { group }
}

extension WorkspaceTab {
  var terminal: SurfaceScrollView? { terminalBody?.face }
  var surface: SurfaceView? { terminalBody?.surfaceView }

  func report(_ event: TerminalEvent) { terminalBody!.terminal.onEvent?(event) }

  func screenText(
    scrollback: Bool, file: StaticString = #filePath, line: UInt = #line
  ) -> String {
    var answer: String??
    terminalBody!.terminal.readText(scrollback: scrollback) { answer = $0 }
    pumpMain(until: { answer != nil }, "画面の文字の読み取りに答える", file: file, line: line)
    return (answer ?? nil) ?? ""
  }

  static func alone(cwd: String, editorSurfaces: EditorSurfaces = .shared) -> WorkspaceTab {
    let group = TabGroup(key: GitWorktreeRoot.root(of: cwd), editorSurfaces: editorSurfaces)
    let tab = WorkspaceTab(
      id: TestTabIds.next(), cwd: cwd, group: group, terminal: TabTerminalFake())
    tab.terminalBody!.makeFace()
    group.view.add(face: tab.tabFace!)
    group.view.show(face: tab.tabFace!)
    return tab
  }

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
      id: TestTabIds.next(),
      harnessConversationId: conversationId,
      cwd: cwd,
      group: group,
      binding: binding,
      explicitTitle: explicitTitle,
      conversationTitle: conversationTitle
    )
    group.view.add(face: tab.tabFace!)
    group.view.show(face: tab.tabFace!)
    return tab
  }

  static func alone(restoring state: TabState, resumeSpawn: @escaping ResumeSpawn) -> WorkspaceTab {
    WorkspaceTab(
      id: state.id ?? TestTabIds.next(),
      restoringTerminalCwd: state.cwd,
      agent: state.agent,
      explicitTitle: state.explicitTitle,
      group: TabGroup(key: GitWorktreeRoot.root(of: state.cwd)),
      terminal: TabTerminalFake(),
      resumeSpawn: resumeSpawn)
  }
}
