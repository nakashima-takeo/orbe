import AppKit
import OrbeEditorCore
import OrbeTestSupport

@testable import Orbe

extension PrFixtures.Scene {
  /// PR の画面に、先頭に概要の絵の区画を置いた `fileCount` 区画の一覧を開く——前の方に、どれも同じ
  /// 60 行の本文の偽のファイル（`pad/` の下。git を読まない）を足し、その後ろに PR の全変更ファイル
  /// （スレッドの付いたファイルは一覧の終わりの方）を置く。PR の中身が読めていなければ nil。
  @discardableResult
  func openOverviewList(fileCount: Int) throws -> EditorDiffList? {
    guard let state = panel.state, let content = state.content else { return nil }
    let session = group.editor
    session.selectScreen(.pullRequest)
    let root = panel.root
    let key = { (path: String) in
      EditorDiff.Key(root: root, path: path, kind: .pullRequest(state))
    }
    let real = content.files.map { key($0.path) }
    let padding = (0..<max(0, fileCount - real.count)).map {
      key(String(format: "pad/f%05d.swift", $0))
    }
    let paths = Set(content.files.map(\.path))
    let surfaces = session.surfaces
    let documents = session.diffSideDocuments
    let list = try EditorDiffList(
      shape: .files,
      lead: PrOverviewZone(panel: panel, state: state, language: surfaces.language),
      files: padding + real, surfaces: surfaces,
      documentStack: { [unowned session] in session.documentStack(of: $0) },
      makeDiff: { key in
        paths.contains(key.path)
          ? try EditorDiff(id: key, documents: documents, surfaces: surfaces)
          : EditorDiff(id: key, source: ListPerfSource(), surfaces: surfaces)
      })
    list.onRelease = { [weak session] diff in session?.release(diff.document) }
    // 偽のファイル列を載せる試行・計測では、PR の変更ファイル列への自動同期で偽の区画を上書きしない。
    panel.onPullRequestChange = { [weak pane] in
      pane?.reviewPopup.pullRequestDidChange()
      pane?.refreshCurrentItem()
    }
    let previous = session.heldDiffList(in: .pullRequest)?.list
    session.setHeldList((.pullRequestOverview(state), list), in: .pullRequest)
    previous?.close()
    session.setSingle(nil, in: .pullRequest)
    session.onChange?()
    return list
  }
}
