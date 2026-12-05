import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 概要の一覧の flow（fixture は `PrFixtures` の PR #131——レビューの修正依頼と承認・チェックの失敗 1・未解決のスレッド 2・
/// 解決済み 4——と、先頭に概要の絵の区画を置いた PR の全変更ファイルの一覧）。開いた直後（Dark）、説明を開いた所、チェックの
/// 一覧を開いた所、題を選んだ所（選択の地）、本体（エディターの右の、一覧を出す領域）が狭い所、Light の外観、未解決の
/// スレッドへなめらかに送って強調した所、変更ファイルが 0 の PR（概要だけの一覧）を撮る。
extension DesignFlowSnapshotTests {
  func testEditorPrOverviewList() throws {
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let stage = try OverviewStage(.pullRequest, queries: queries)
    defer { stage.close() }
    let empty = try OverviewStage(.noFiles, queries: queries)
    defer { empty.close() }
    var current = stage
    try current.shoot(
      "editor_pr_overview_list", to: previewDir("flows"), current: { current },
      steps: [
        ("opened", { try stage.open() }),
        (
          "description_open",
          {
            stage.scene.panel.isDescriptionOpen = true
            pumpMain(
              until: { stage.scene.panel.pullRequestDescription.blocks != nil }, "説明を段の列へ変換し終える")
            try stage.settle()
          }
        ),
        (
          "checks_open",
          {
            stage.scene.panel.isDescriptionOpen = false
            stage.scene.panel.isChecksOpen = true
            try stage.settle()
          }
        ),
        ("title_selected", { try stage.selectTitle() }),
        ("narrow", { try stage.resize(width: 640) }),
        (
          "light",
          {
            try stage.resize(width: 1100)
            stage.window.appearance = NSAppearance(named: .aqua)
            try stage.settle()
          }
        ),
        (
          "thread_revealed",
          {
            stage.window.appearance = NSAppearance(named: .darkAqua)
            try stage.revealThread()
          }
        ),
        (
          "no_files",
          {
            try empty.open()
            current = empty
          }
        ),
      ])
  }
}

@MainActor
private final class OverviewStage {
  let scene: PrFixtures.Scene
  let window: NSWindow
  private var pane: EditorPaneView { scene.pane }

  init(_ answer: PrFixtures.Answer, queries: URL) throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal のデバイスが無い環境では面を作らない")
    scene = try PrFixtures.scene(answer, queriesRoot: queries, in: TestScratch.caseDir)
    scene.review.showOverviewThreads()
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = scene.pane
    scene.pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    scene.pane.layoutSubtreeIfNeeded()
    let scene = scene
    pumpMain(until: { scene.isReady }, "PR の中身と手元とのずれと結果が揃う")
  }

  func close() {
    window.contentView = nil
    scene.cleanup()
  }

  private func list() throws -> EditorDiffList { try XCTUnwrap(pane.diffList) }

  private func stack() throws -> MetalSurfaceStack {
    try XCTUnwrap(try list().stack as? MetalSurfaceStack)
  }

  func open() throws {
    try XCTUnwrap(try scene.openOverviewList(), "PR の中身が読めている")
    pane.layoutSubtreeIfNeeded()
    try settle()
  }

  func resize(width: CGFloat) throws {
    window.setContentSize(NSSize(width: width, height: window.frame.height))
    pane.layoutSubtreeIfNeeded()
    try settle()
  }

  /// 題の 1 行目を、トリプルクリックと同じく段落ごと選ぶ。
  func selectTitle() throws {
    let stack = try stack()
    let lead = try XCTUnwrap(try list().lead)
    let entry = try XCTUnwrap(stack.drawnEntry(of: ObjectIdentifier(lead)))
    stack.beginTextSelection(entry, text: "title", offset: 0, clicks: 3, extending: false)
    try settle()
  }

  /// README.md の未解決のスレッドへなめらかに送って強調し、強調が出ている間に撮れるよう、強調が出るまで待つ。
  func revealThread() throws {
    let list = try list()
    let readme = try XCTUnwrap(list.files.first { $0.path == "README.md" })
    list.reveal(
      .thread("T_ren", comment: "C_21", highlight: true), in: readme, motion: .editorSmooth)
    pumpMain(
      until: { list.diff(of: readme)?.comments?.zone(thread: "T_ren")?.isHighlighted == true },
      "スレッドへ送って強調する")
    try settle()
  }

  /// 見えている区画の差分が届き、差分の文書の構文の色を付け終えるまで待つ。
  func settle() throws {
    let list = try list()
    let visible = {
      list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
        .filter { !list.isCollapsed($0) }
    }
    pumpMain(
      until: {
        !list.preparingScheduled
          && visible().allSatisfy { list.diff(of: $0).map { $0.content != .loading } ?? false }
      }, "見えている区画の差分が届く")
    for diff in list.prepared.values {
      diff.old?.waitUntilCaughtUp()
      diff.newRevision?.waitUntilCaughtUp()
      diff.document?.waitUntilCaughtUp()
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
  }

  /// 手順ごとに、そのときの舞台 `current` のウィンドウの中身を撮る（名前と保存先は他の flow と同じ）。
  func shoot(
    _ name: String, to directory: URL, current: () -> OverviewStage,
    steps: [(label: String, action: () throws -> Void)]
  ) throws {
    for (index, step) in steps.enumerated() {
      try step.action()
      let stage = current()
      stage.pane.layoutSubtreeIfNeeded()
      try stage.stack().place.flush()
      let rep = try XCTUnwrap(stage.pane.bitmapImageRepForCachingDisplay(in: stage.pane.bounds))
      stage.pane.cacheDisplay(in: stage.pane.bounds, to: rep)
      let url = directory.appendingPathComponent(
        String(format: "%@_%02d_%@.png", name, index, step.label))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }
}
