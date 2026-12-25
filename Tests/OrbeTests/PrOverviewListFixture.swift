import AppKit
import OrbeEditorCore
import OrbeTestSupport

@testable import Orbe

extension PrFixtures.Scene {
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
