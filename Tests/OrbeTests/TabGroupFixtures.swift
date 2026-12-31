import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension GroupFaces {
  func rekey(_ key: String) {
    group.rekey(key)
    groupDidRekey()
  }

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
  let terminal: SurfaceScrollView
  let faces: GroupFaces

  init(cwd: String, editorSurfaces: EditorSurfaces = .shared) {
    tab = .alone(cwd: cwd)
    faces = GroupFaces(group: tab.group, editorSurfaces: editorSurfaces)
    terminal = SurfaceScrollView(
      surfaceView: SurfaceView(frame: .zero, terminal: tab.terminalBody!.terminal))
    faces.view.add(face: .terminal(terminal))
    faces.view.show(face: .terminal(terminal))
  }
}

extension SurfaceScrollView {
  static func lone() -> SurfaceScrollView {
    SurfaceScrollView(surfaceView: SurfaceView(frame: .zero, terminal: TabTerminalFake()))
  }
}

extension WindowController {
  func harnessHost(of body: HarnessTabBody) -> HarnessTabHostView? {
    store.allTabs().first { $0.tab.harnessBody === body }.flatMap { harnessHost(of: $0.tab) }
  }
}

extension WorkspaceTab {
  func emitsToControlAPI() -> WorkspaceTab {
    onEvent = { [weak self] event in
      guard let self,
        let event = ControlEvent(
          event, tabId: id, localization: LocalizationStore(language: .ja))
      else { return }
      ControlServer.shared.emit(event)
    }
    return self
  }

  func report(_ event: TerminalEvent) { terminalBody!.terminal.onEvent?(event) }

  func screenText(
    scrollback: Bool, file: StaticString = #filePath, line: UInt = #line
  ) -> String {
    var answer: String??
    terminalBody!.terminal.readText(scrollback: scrollback) { answer = $0 }
    pumpMain(until: { answer != nil }, "画面の文字の読み取りに答える", file: file, line: line)
    return (answer ?? nil) ?? ""
  }

  static func alone(cwd: String) -> WorkspaceTab {
    WorkspaceTab(
      id: TestTabIds.next(), cwd: cwd, group: TabGroup(key: GitWorktreeRoot.root(of: cwd)),
      terminal: TabTerminalFake())
  }

  static func aloneHarness(
    cwd: String,
    conversationId: UUID = UUID(),
    binding: HarnessTabBinding = .fresh(),
    explicitTitle: String? = nil,
    conversationTitle: String? = nil
  ) -> WorkspaceTab {
    WorkspaceTab(
      id: TestTabIds.next(),
      harnessConversationId: conversationId,
      cwd: cwd,
      group: TabGroup(key: GitWorktreeRoot.root(of: cwd)),
      binding: binding,
      explicitTitle: explicitTitle,
      conversationTitle: conversationTitle
    )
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
