import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 概要の一覧の flow（fixture は `PrFixtures` の PR #131——レビューの修正依頼と承認・チェックの失敗 1・未解決のスレッド 2・
/// 解決済み 4——を製品の自動表示の道で開いた、先頭に概要の絵の区画を置いた PR の全変更ファイルの一覧）。
/// 自動表示（確認済み 3 ファイル畳み）→ 確認済みのファイルをトグルで開き直した所（見本 `08` 照合）→ 確認済みにした直後 →
/// 確認済みを外した直後 → 説明を開いた所 → チェックの一覧を開いた所 → 題を選んだ所 → 狭い幅 → Light →
/// 確認済みで畳んだファイルの未解決スレッドへ「表示」でなめらかに送って強調した所 → 見出しパスから個別（戻りボタン「概要」）→
/// 戻りボタンで戻った一覧（位置維持）→ 一覧の中でコメントを足す・返信する → 変更ファイル 0 の PR（概要だけの一覧）。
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
        ("reopened_viewed", { try stage.reopenViewed("src/agent/EmitBuffer.swift") }),
        ("viewed_marked", { try stage.toggleViewed("src/agent/StateHooks.swift", to: true) }),
        ("viewed_unmarked", { try stage.toggleViewed("src/agent/StateHooks.swift", to: false) }),
        ("description_open", { try stage.openDescription() }),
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
            stage.scene.panel.isChecksOpen = false
            try stage.revealCollapsedThread()
          }
        ),
        ("single", { try stage.openSingleFromHeader("src/agent/StateHooks.swift") }),
        ("back", { try stage.backToOverviewList() }),
        ("list_comment", { try stage.commentInList() }),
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
    let pane = pane
    pumpMain(until: { pane.diffList != nil }, "PR の中身が揃って概要の一覧が自動で出る")
    pane.layoutSubtreeIfNeeded()
    try settle()
  }

  /// 確認済みで畳まれたファイル `path` をトグルで開き直し、見本 `08` と同じ構図にする。
  func reopenViewed(_ path: String) throws {
    let list = try list()
    let key = try XCTUnwrap(list.files.first { $0.path == path })
    list.setCollapsed(false, of: key)
    try settle()
  }

  /// `path` の確認済みを切り替え、一覧の畳み追従が反映されるまで待つ。
  func toggleViewed(_ path: String, to expected: Bool) throws {
    let list = try list()
    let key = try XCTUnwrap(list.files.first { $0.path == path })
    scene.panel.toggleViewed(path)
    pumpMain(until: { list.isCollapsed(key) == expected }, "確認済みの変化に一覧の畳みが追従する")
    try settle()
  }

  func resize(width: CGFloat) throws {
    window.setContentSize(NSSize(width: width, height: window.frame.height))
    pane.layoutSubtreeIfNeeded()
    try settle()
  }

  /// 説明を開き、実際の組版完了を待つ。
  func openDescription() throws {
    scene.panel.isDescriptionOpen = true
    let pane = pane
    pumpMain(
      until: { (pane.diffList?.lead as? PrOverviewZone)?.isDescriptionSettled == true },
      "説明の本文を組み終える")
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

  /// README.md を確認済みにして畳んだ上で、概要の「表示」と同じ入口から未解決スレッドへ送って強調する。
  func revealCollapsedThread() throws {
    try toggleViewed("README.md", to: true)
    let list = try list()
    let readme = try XCTUnwrap(list.files.first { $0.path == "README.md" })
    let thread = try XCTUnwrap(
      scene.panel.state?.placements.unresolvedThreads.first { $0.path == "README.md" })
    scene.panel.showThread(thread)
    pumpMain(
      until: {
        !list.isCollapsed(readme)
          && list.diff(of: readme)?.comments?.zone(thread: thread.thread)?.isHighlighted == true
      }, "畳んでいたファイルが開き、スレッドへ送って強調される")
    try settle()
  }

  /// 一覧の見出しのパス押下から個別の差分を開く（戻りボタン「概要」と未解決数が出る）。
  func openSingleFromHeader(_ path: String) throws {
    let key = try XCTUnwrap(try list().files.first { $0.path == path })
    pane.headerDidPress(key, .path)
    let pane = pane
    pumpMain(until: { pane.diff?.id == key }, "個別の差分が開く")
    try settle()
  }

  /// 個別の見出しの戻りボタン「概要」から一覧へ戻る（保持していた位置が残る）。
  func backToOverviewList() throws {
    let key = try XCTUnwrap(pane.diff?.id)
    pane.headerDidPress(key, .back)
    let pane = pane
    pumpMain(until: { pane.diff == nil && pane.diffList != nil }, "概要の一覧へ戻る")
    try settle()
  }

  /// 一覧の中で StateHooks.swift の行に新しいコメント欄を開いて入力し、既存スレッドへも返信を打つ。
  func commentInList() throws {
    let list = try list()
    let key = try XCTUnwrap(list.files.first { $0.path == PrFixtureReview.path })
    list.reveal(.line(DiffLine(version: .new, line: 10)), in: key, motion: .instant)
    try settle()
    let diff = try XCTUnwrap(list.diff(of: key))
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    diff.comments?.openDraft(.at(.new, 7))
    try settle()
    if let draft = diff.comments?.draft(at: .at(.new, 7)) {
      surface.replaceText(of: draft.composer.field, with: "一覧のまま新しいコメントを足せる。")
    }
    if let thread = diff.comments?.zone(thread: "T_sora") {
      surface.replaceText(of: thread.composer.field, with: "テストを追加して対応します。")
    }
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
