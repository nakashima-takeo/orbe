import AppKit
import OrbeEditorCore
import OrbeTestSupport

@testable import Orbe

extension PrFixtures.Scene {
  func prepareOverviewFiles(_ fileCount: Int) throws {
    guard let state = panel.state else { return }
    let expected = expectedFiles(for: fileCount)
    minimumFiles = fileCount
    let wasWatched = state.isWatched
    keepWatching(state)
    if wasWatched, state.content?.files.count != expected {
      state.reload()
    }
    pumpMain(
      until: {
        !state.isReading && !state.isReadingReview && state.content?.files.count == expected
          && state.diffEnds != nil && self.isReady
      }, timeout: 60, "\(expected) files: PR の中身と端が揃う")
    let session = group.editor
    if session.chosenScreen != .pullRequest {
      session.selectScreen(.pullRequest)
    }
    pane.layoutSubtreeIfNeeded()
    pumpMainOnce()
    pane.show(.empty)
    let previous = session.heldDiffList(in: .pullRequest)?.list
    session.setHeldList(nil, in: .pullRequest)
    previous?.close()
    session.setSingle(nil, in: .pullRequest)
  }

  @discardableResult
  func openOverviewList(fileCount: Int) throws -> EditorDiffList? {
    guard let state = panel.state else { return nil }
    let expected = expectedFiles(for: fileCount)
    if state.content?.files.count != expected {
      try prepareOverviewFiles(fileCount)
    }
    guard state.content != nil else { return nil }
    let session = group.editor
    let root = panel.root
    let files = state.changedFiles.order(asTree: panel.asTree).files.map {
      EditorDiff.Key(root: root, path: $0.path, kind: .pullRequest(state))
    }
    let surfaces = session.surfaces
    let documents = session.diffSideDocuments
    let list = try EditorDiffList(
      shape: .files,
      lead: PrOverviewZone(panel: panel, state: state, language: surfaces.language),
      files: files, surfaces: surfaces,
      documentStack: { [unowned session] in session.documentStack(of: $0) },
      makeDiff: { key in
        !key.path.hasPrefix(PrFixtures.paddingPrefix)
          ? try EditorDiff(id: key, documents: documents, surfaces: surfaces)
          : EditorDiff(id: key, source: ListPerfSource(), surfaces: surfaces)
      })
    list.onRelease = { [weak session] diff in session?.release(diff.document) }
    let previous = session.heldDiffList(in: .pullRequest)?.list
    session.setHeldList((.pullRequestOverview(state), list), in: .pullRequest)
    previous?.close()
    session.setSingle(nil, in: .pullRequest)
    if session.chosenScreen != .pullRequest {
      session.selectScreen(.pullRequest)
    } else {
      session.onChange?()
    }
    return list
  }
}
