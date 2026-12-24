import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 文字サイズの変更（`⌘=` / `⌘-` / `⌘0`）の振る舞いスナップショット。下端の維持・読み返し中の位置・書きかけと取り消し・
/// 0 ターン目ドラフト・別のハーネスタブとの共有を、実 `WindowController` へのキー入力で Dark / Light の対に撮る。
extension DesignFlowSnapshotTests {
  func testHarnessTextZoom() throws {
    let stage = try HarnessTextZoomStage(size: NSSize(width: 920, height: 720))
    defer { stage.tearDown() }
    placeOffscreen(stage.window)
    let dir = previewDir("flows")

    stage.showConversations()
    try stage.capture("bottom_100", index: 0, dir: dir)
    stage.assertKeepsBottom()

    try stage.press("=", times: 2)
    try stage.capture("bottom_120", index: 1, dir: dir)
    stage.assertKeepsBottom()

    try stage.press("=", times: 2)
    try stage.capture("bottom_140", index: 2, dir: dir)
    stage.assertKeepsBottom()

    stage.stream.scrollPage(.previous)
    stage.settle()
    let readingTurn = try XCTUnwrap(stage.stream.turnSpine.activeTurnIndex)
    try stage.press("-")
    try stage.capture("away_130", index: 3, dir: dir)
    XCTAssertTrue(stage.stream.showsComposerLiveStatus)
    XCTAssertEqual(
      try XCTUnwrap(stage.stream.turnSpine.activeTurnIndex), readingTurn, accuracy: 1)

    try stage.press("0")
    try stage.capture("reset_100", index: 4, dir: dir)
    XCTAssertEqual(stage.percent, 100)

    try stage.editComposer()
    try stage.press("=", times: 3)
    try stage.capture("composer_130", index: 5, dir: dir)
    let field = try stage.composerField()
    XCTAssertEqual(field.string, HarnessTextZoomStage.editedDraft)
    XCTAssertEqual(field.selectedRange(), HarnessTextZoomStage.draftSelection)

    try stage.press("z")
    try stage.capture("composer_undo", index: 6, dir: dir)
    XCTAssertEqual(field.string, HarnessTextZoomStage.draft)

    stage.showDraftScreen()
    try stage.press("=")
    try stage.capture("draft_140", index: 7, dir: dir)
    XCTAssertEqual(stage.percent, 140)

    stage.select(tab: 1)
    try stage.capture("second_tab_140", index: 8, dir: dir)
    stage.assertKeepsBottom()
  }
}

/// 倍率とスクロール位置を保つため、1 枚の窓を保ったまま外観だけを切り替えて撮る。
@MainActor
private final class HarnessTextZoomStage {
  static let draft = "文字サイズを変えても、\n書きかけの指示は\nそのまま残ります。"
  static let editedDraft = "文字サイズを変えても、\n書きかけは\nそのまま残ります。"
  static let draftSelection = NSRange(location: 0, length: 6)

  let window: OffscreenOrbeWindowFake
  private let controller: WindowController
  private let tabs: [WorkspaceTab]
  private var shownTab = 0

  init(size: NSSize) throws {
    let dir = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [TabState(cwd: dir, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(state).write(to: try XCTUnwrap(WorkspacePersistence.fileURL))
    window = OffscreenOrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    let controller = WindowController(window: window)
    self.controller = controller
    window.isKey = true
    tabs = try [false, true].map { isSecond in
      let opened = try XCTUnwrap(
        controller.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: !isSecond))
      let tab = try XCTUnwrap(controller.controlResolveTab(opened.tabId))
      tab.harnessBody?.cancelResumeTask()
      return tab
    }
  }

  func tearDown() {
    controller.finalizeHarnessForTermination()
    window.contentView = nil
    settle(0.02)
  }

  var stream: HarnessStreamModel { tabs[shownTab].harnessBody!.hostView.streamModel! }
  var percent: Int { controller.harnessTextZoom.percent }

  /// 両方のタブに会話の下端を表示し、1 つ目を前面に残す。
  func showConversations() {
    for tab in [1, 0] {
      select(tab: tab)
      show(DesignSceneFixtures.harnessKeyboardScrollModel())
      stream.jumpToBottom(animated: false)
      settle()
    }
    focusComposer()
  }

  func showDraftScreen() {
    show(DesignSceneFixtures.harnessDraftModel())
    focusComposer()
  }

  func select(tab index: Int) {
    controller.select(.tab(tabs[index]))
    shownTab = index
    settle()
  }

  func press(_ key: String, times: Int = 1) throws {
    for _ in 0..<times {
      let event = NSEvent.key(key)
      if !window.performKeyEquivalent(with: event) {
        XCTAssertEqual(key, "z", "文字サイズのキーは面が受ける")
        try composerField().undoManager?.undo()
      }
    }
    settle()
  }

  /// 複数行を打ち、一部を消し、一部を選ぶ。
  func editComposer() throws {
    let field = try composerField()
    field.insertText(Self.draft, replacementRange: NSRange(location: NSNotFound, length: 0))
    field.breakUndoCoalescing()
    settle()
    let removed = (Self.draft as NSString).range(of: "の指示")
    field.insertText("", replacementRange: removed)
    field.breakUndoCoalescing()
    field.setSelectedRange(Self.draftSelection)
    settle()
    XCTAssertEqual(field.string, Self.editedDraft)
  }

  func composerField() throws -> MessageTextView {
    try XCTUnwrap(window.firstResponder as? MessageTextView, "入力欄に焦点がある")
  }

  func assertKeepsBottom(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(
      stream.scrollTracker(for: "s1").isPinnedToBottom, "下端ピン", file: file, line: line)
    XCTAssertFalse(stream.showsComposerLiveStatus, "↓ 最新へ が出ない", file: file, line: line)
  }

  func capture(_ label: String, index: Int, dir: URL) throws {
    let target = try XCTUnwrap(window.contentView)
    for dark in [true, false] {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.appearance = appearance
      target.appearance = appearance
      settle(0.1)
      let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
      target.cacheDisplay(in: target.bounds, to: rep)
      let file = dir.appendingPathComponent(
        String(format: "harness_text_zoom_%02d_%@%@.png", index, label, dark ? "" : "_light"))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
      print("[flow] wrote \(file.path)")
    }
  }

  func settle(_ seconds: TimeInterval = 0.3) {
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    window.contentView?.layoutSubtreeIfNeeded()
  }

  private func show(_ scene: HarnessStreamModel) {
    stream.previewSource = scene.previewSource
    stream.reloadAll()
    settle()
  }

  private func focusComposer() {
    tabs[shownTab].harnessBody?.hostView.focus(in: window)
    settle(0.1)
  }
}
