import XCTest

@testable import Orbe

extension ScmPanel {
  func click(_ id: ScmRowID) {
    guard let row = layout.index[id] else { return XCTFail("クリックする行が一覧に無い: \(id)") }
    click(row, in: layout)
  }
}

extension PrPanel {
  func click(_ id: PrRowID) {
    guard let row = layout.index[id] else { return XCTFail("クリックする行が一覧に無い: \(id)") }
    click(row, in: layout)
  }
}

extension EditorPaneView {
  func showsDiff(of path: String) -> Bool {
    guard let diff, diff.id.path == path else { return false }
    if case .unavailable = diff.content { return true }
    return diff.content == .ready && diff.placement == .placed && !diff.pending
  }
}
