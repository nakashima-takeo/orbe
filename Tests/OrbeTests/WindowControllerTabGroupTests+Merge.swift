import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerTabGroupTests {
  private struct Merge {
    let wc: WindowController
    let moving: WorkspaceTab
    let staying: WorkspaceTab
    let folder: String

    var leaving: GroupFaces { wc.faces(of: moving.group) }
    var remaining: GroupFaces { wc.faces(of: staying.group) }

    func run() {
      moving.report(.pwd(folder))
      XCTAssertTrue(moving.group === staying.group, "前提: 連が合わさる")
    }
  }

  private func merge(
    openIn leaving: [URL] = [], _ remaining: [URL] = [], activeTab: Int = 0
  ) throws -> Merge {
    let folders = try ["one", "two"].map { name in
      let url = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      return url.resolvingSymlinksInPath().path
    }
    let groups = zip(folders, [leaving, remaining]).compactMap { folder, files in
      files.isEmpty
        ? nil
        : GroupState(
          root: folder,
          editor: EditorState(documents: .init(open: files.map(\.path), active: files[0].path)))
    }
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: "/tmp", activeTab: activeTab,
            tabs: folders.map { .terminal(cwd: $0) }, groups: groups)
        ]))
    let wc = WindowController(terminals: TabTerminalsFake())
    return Merge(
      wc: wc, moving: wc.current.tabs[0], staying: wc.current.tabs[1], folder: folders[1])
  }

  private func file(_ name: String) throws -> URL {
    let url = TestScratch.caseDir.resolvingSymlinksInPath().appendingPathComponent(name)
    try Data(name.utf8).write(to: url)
    return url
  }

  @MainActor private func edit(_ url: URL, in faces: GroupFaces) throws -> EditorDocument {
    let document = try faces.editor.open(url, as: .pinned)
    document.surface.placeView.perform(Selector(("insertText:")), with: "y")
    XCTAssertTrue(document.isDirty, "前提: 未保存")
    return document
  }

  @MainActor func testMergingGroupsKeepsTheUnsavedDocumentsOfTheGroupThatGoesAway() throws {
    let merge = try merge()
    let (a, b) = (try file("a.txt"), try file("b.txt"))
    let edited = try edit(a, in: merge.leaving)
    try merge.remaining.openFile(b)

    merge.run()

    XCTAssertEqual(merge.remaining.editor.documents.map(\.url), [b, a])
    XCTAssertTrue(merge.remaining.editor.documents.last === edited)
    XCTAssertTrue(edited.isDirty)
    XCTAssertEqual(merge.wc.unsavedDocuments().map(\.url), [a])
    XCTAssertEqual(
      merge.staying.group.groupState()?.editor.documents,
      .init(open: [b.path, a.path], active: b.path))
  }

  @MainActor func testMergingGroupsThatOpenTheSameFileKeepsTheUnsavedOne() throws {
    for isLeavingUnsaved in [true, false] {
      let merge = try merge()
      let shared = try file("shared.txt")
      let (unsaved, saved) =
        isLeavingUnsaved ? (merge.leaving, merge.remaining) : (merge.remaining, merge.leaving)
      let edited = try edit(shared, in: unsaved)
      try saved.openFile(shared)

      merge.run()

      XCTAssertEqual(merge.remaining.editor.documents.map(\.url), [shared])
      XCTAssertTrue(merge.remaining.editor.documents.first === edited)
      XCTAssertTrue(edited.isDirty)
      XCTAssertEqual(
        merge.staying.group.groupState()?.editor.documents,
        .init(open: [shared.path], active: shared.path))
    }
  }

  @MainActor func testMergingWithAGroupWhoseEditorWasNeverShownKeepsBothLists() throws {
    let (a, b) = (try file("a.txt"), try file("b.txt"))

    let leavingUnopened = try merge(openIn: [a], activeTab: 1)
    XCTAssertTrue(leavingUnopened.leaving.editor.documents.isEmpty, "前提: まだ開いていない")
    let editedB = try edit(b, in: leavingUnopened.remaining)
    leavingUnopened.run()
    XCTAssertEqual(
      leavingUnopened.staying.group.groupState()?.editor.documents?.open.sorted(),
      [a.path, b.path])
    XCTAssertTrue(leavingUnopened.remaining.editor.documents.contains { $0 === editedB })
    XCTAssertTrue(editedB.isDirty)

    let remainingUnopened = try merge(openIn: [], [b])
    let editedA = try edit(a, in: remainingUnopened.leaving)
    remainingUnopened.run()
    XCTAssertEqual(
      remainingUnopened.staying.group.groupState()?.editor.documents?.open.sorted(),
      [a.path, b.path])
    XCTAssertTrue(remainingUnopened.remaining.editor.documents.contains { $0 === editedA })
    XCTAssertTrue(editedA.isDirty)
  }
}
