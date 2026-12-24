import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス面へのファイル・フォルダのドロップ（Dark / Light 両外観）。ドラフトへ複数ファイル → 会話の下書きの途中へ
/// フォルダ → 確認カード単体では受けない、の順に、実 `WindowController` と実 `HarnessTabHostView` の受け口を
/// `FakeDraggingInfo` で駆動して撮る。
extension DesignFlowSnapshotTests {
  func testHarnessFileDrop() throws {
    let dir = previewDir("flows")
    for dark in [true, false] {
      let stage = try HarnessFileDropFlowStage(size: NSSize(width: 920, height: 680), dark: dark)
      defer { stage.tearDown() }

      let files = ["docs/設計 メモ.md", "docs/plan.md"]
        .map { URL(fileURLWithPath: stage.cwd).appendingPathComponent($0) }
      XCTAssertEqual(stage.enter(files), .copy)
      try stage.capture(index: 0, label: "draft_hover", dir: dir)
      XCTAssertTrue(stage.drop(files))
      XCTAssertEqual(stage.draft, "\"docs/設計 メモ.md\" docs/plan.md")
      try stage.capture(index: 1, label: "draft_dropped", dir: dir)

      stage.show(try Self.longConversationWithCode())
      try stage.type("この  の構成を確認してください", caret: 3)
      let folder = [
        URL(fileURLWithPath: stage.cwd).appendingPathComponent("docs/design", isDirectory: true)
      ]
      XCTAssertEqual(stage.enter(folder), .copy)
      try stage.capture(index: 2, label: "stream_hover", dir: dir)
      XCTAssertTrue(stage.drop(folder))
      XCTAssertEqual(stage.draft, "この docs/design の構成を確認してください")
      try stage.capture(index: 3, label: "stream_dropped", dir: dir)

      stage.show(
        try XCTUnwrap(DesignSceneFixtures.harnessInquiryQuestionModel().previewSource))
      XCTAssertEqual(stage.enter(folder), [])
      try stage.capture(index: 4, label: "inquiry_refused", dir: dir)
    }
  }

  /// 見出し・コード・表のある回答で始まり、発言ジャンプバーが出る長い会話。
  private static func longConversationWithCode() throws -> HarnessStreamModel.PreviewSource {
    let long = try XCTUnwrap(DesignSceneFixtures.harnessKeyboardScrollModel().previewSource)
    let code = try XCTUnwrap(DesignSceneFixtures.harnessMarkdownConversationModel().previewSource)
    return HarnessStreamModel.PreviewSource(
      screenMode: code.screenMode, cwd: code.cwd, sessions: code.sessions,
      entriesBySession: code.entriesBySession.merging(long.entriesBySession, uniquingKeysWith: +),
      pendingBySession: [:], activeGroupsByParent: [:], inquiries: [], waitsBySession: [:],
      previewNow: code.previewNow, workingLocation: DesignSceneFixtures.harnessWorkingLocation())
  }
}

@MainActor
private final class HarnessFileDropFlowStage {
  private let dark: Bool
  private let window: OrbeWindowFake
  private let controller: WindowController
  private let host: HarnessTabHostView
  private let stream: HarnessStreamModel
  private var pasteboards: [NSPasteboard] = []

  var cwd: String { stream.resolvedCwdPath() }
  var draft: String { stream.composer.draft }

  init(size: NSSize, dark: Bool) throws {
    self.dark = dark
    let dir = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)])
      ])
    try JSONEncoder().encode(state).write(to: try XCTUnwrap(WorkspacePersistence.fileURL))

    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.appearance = appearance
    controller = WindowController(window: window)
    window.contentView?.appearance = appearance
    window.isKey = true

    let opened = try XCTUnwrap(
      controller.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let tab = try XCTUnwrap(controller.controlResolveTab(opened.tabId))
    tab.harnessBody?.cancelResumeTask()
    host = try XCTUnwrap(tab.harnessBody?.hostView)
    stream = try XCTUnwrap(host.streamModel)
    settle()
  }

  func tearDown() {
    pasteboards.forEach { $0.releaseGlobally() }
    controller.finalizeHarnessForTermination()
    window.contentView = nil
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
  }

  /// 下書きを空にしてから、`source` の会話へ切り替える。
  func show(_ source: HarnessStreamModel.PreviewSource) {
    stream.composer.updateDraftFromUser("")
    settle()
    stream.previewSource = source
    stream.reloadAll()
    settle()
  }

  func type(_ text: String, caret: Int) throws {
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(composer)
    composer.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    composer.setSelectedRange(NSRange(location: caret, length: 0))
  }

  func enter(_ urls: [URL]) -> NSDragOperation {
    host.fileDropView.draggingEntered(drag(urls))
  }

  func drop(_ urls: [URL]) -> Bool {
    host.fileDropView.performDragOperation(drag(urls))
  }

  func capture(index: Int, label: String, dir: URL) throws {
    settle()
    let target = try XCTUnwrap(window.contentView)
    let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
    target.cacheDisplay(in: target.bounds, to: rep)
    let file = dir.appendingPathComponent(
      String(format: "harness_file_drop_%02d_%@%@.png", index, label, dark ? "" : "_light"))
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
    print("[flow] wrote \(file.path)")
  }

  private func drag(_ urls: [URL]) -> FakeDraggingInfo {
    let pasteboard = NSPasteboard.withUniqueName()
    pasteboards.append(pasteboard)
    pasteboard.writeObjects(urls.map { $0 as NSURL })
    return FakeDraggingInfo(at: NSPoint(x: 460, y: 340), pasteboard: pasteboard)
  }

  private func settle() {
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    window.contentView?.layoutSubtreeIfNeeded()
  }
}
