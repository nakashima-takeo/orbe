import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerControlTests {
  func testOpenDiffShowsTheDiffAndFocusesIt() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "changed\n")
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(
      wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))
    let pane = wc.faces(of: tab.group).view.editor
    MainActor.assumeIsolated { wc.faces(of: tab.group).editor.selectScreen(.files) }

    let result = wc.controlOpenDiff(tabId: tabId, path: "a.txt", kind: .workingTree)
    guard case .success = result else { return XCTFail("\(result)") }
    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen, "エディターが開く")
    let opened = try XCTUnwrap(MainActor.assumeIsolated { pane.diff }, "Files の画面からでも本体に出る")
    XCTAssertEqual(
      MainActor.assumeIsolated { opened.id },
      EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree), "根と根からの相対パスの diff")
    pumpMain(
      until: { MainActor.assumeIsolated { pane.diff?.content == .ready } }, "中身が届く")
    pumpMain(
      until: {
        MainActor.assumeIsolated {
          pane.scm.selection == .file(.changes, "a.txt")
        }
      }, "左の列でその行を選ぶ")
    _ = wc.controlOpenDiff(tabId: tabId, path: repo.url("a.txt").path, kind: .workingTree)
    XCTAssertTrue(wc.window.firstResponder === pane.focusTarget, "開き直すと diff の面へフォーカス")
    XCTAssertTrue(
      MainActor.assumeIsolated { wc.faces(of: tab.group).editor.diff(on: .changes) } === opened,
      "同じ diff は開き直さない"
    )
  }

  func testOpenDiffWhileTheChangesListHoldsTheFocusPutsTheFocusOnTheDiff() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "changed\n")
    try repo.write("b.txt", "new\n")
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(
      wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))
    let pane = wc.faces(of: tab.group).view.editor
    nextTurn()
    MainActor.assumeIsolated { wc.faces(of: tab.group).editor.selectScreen(.files) }
    wc.handleWindowCommand(.toggleEditorFace)
    XCTAssertTrue(MainActor.assumeIsolated { pane.sidebar.isOpen }, "前提: 左の列を開いている")
    pane.switchScreen(.changes)
    XCTAssertTrue(MainActor.assumeIsolated { pane.scm.layout.items.isEmpty }, "前提: 列の行はまだ無い")
    XCTAssertEqual(pane.heldListFocus, .changes, "前提: 行を待って焦点を預かる")

    let result = wc.controlOpenDiff(tabId: tabId, path: "b.txt", kind: .workingTree)
    guard case .success = result else { return XCTFail("\(result)") }
    pumpMain(
      until: {
        MainActor.assumeIsolated { !pane.scm.layout.items.isEmpty && pane.diff?.content == .ready }
      }, "行と中身が出る")
    nextTurn()
    XCTAssertTrue(wc.window.firstResponder === pane.focusTarget, "焦点は diff の本文に着く")
  }

  func testOpenDiffTakesAFileGoneWithItsParentDirectory() throws {
    let repo = try TempGitRepo()
    XCTAssertTrue(repo.root.hasPrefix("/var/"), "前提: 根は /private を畳んだ綴り")
    try repo.write("sub/b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "sub"]).isSuccess)
    try FileManager.default.removeItem(at: repo.dir.appendingPathComponent("sub"))
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(
      wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))

    let result = wc.controlOpenDiff(
      tabId: tabId, path: "/private" + repo.root + "/sub/b.txt", kind: .workingTree)
    guard case .success = result else { return XCTFail("\(result)") }
    XCTAssertEqual(
      MainActor.assumeIsolated { wc.faces(of: tab.group).editor.diff(on: .changes)?.id },
      EditorDiff.Key(root: repo.root, path: "sub/b.txt", kind: .workingTree))
  }

  func testOpenDiffErrors() throws {
    let wc = try restore(activeWorkspace: 0, [tabbed("main")])
    let tabId = try XCTUnwrap(
      wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    if case .failure(let error) = wc.controlOpenDiff(tabId: 999_999, path: "/tmp/x", kind: .staged)
    {
      XCTAssertEqual(error.code, -32004)
    } else {
      XCTFail("未知のタブ")
    }
    let outside = try caseFile("plain.txt", "x")
    if case .failure(let error) = wc.controlOpenDiff(
      tabId: tabId, path: outside.path, kind: .workingTree)
    {
      XCTAssertEqual(error.code, -32000, "git 管理外")
    } else {
      XCTFail("git 管理外は断る")
    }
  }

  func testOpenDiffRefusesAPathInAnotherWorktree() throws {
    let repo = try TempGitRepo()
    let other = try TempGitRepo()
    try other.write("a.txt", "changed\n")
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(
      wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))
    MainActor.assumeIsolated { wc.faces(of: tab.group).editor.selectScreen(.files) }

    let path = other.url("a.txt").path
    guard
      case .failure(let error) = wc.controlOpenDiff(tabId: tabId, path: path, kind: .workingTree)
    else { return XCTFail("別の worktree は断る") }
    XCTAssertEqual(error.code, -32000)
    XCTAssertEqual(error.message, "not in the tab's worktree: \(path)")
    XCTAssertNil(
      MainActor.assumeIsolated { wc.faces(of: tab.group).editor.diff(on: .changes) }, "diff は開かない")
    XCTAssertEqual(
      MainActor.assumeIsolated { wc.faces(of: tab.group).editor.screen }, .files, "画面は変わらない")
  }

  func testWorktreeRelativePathHandlesNormalizationAndCombiningMarks() {
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/repo", root: "/repo", lastComponent: "a.txt"),
      "a.txt", "directory == root はファイル名のみ")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/repo/sub/deep", root: "/repo", lastComponent: "a.txt"),
      "sub/deep/a.txt", "worktree 配下は相対パスを返す")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/Users/cafe\u{0301}/sub", root: "/Users/caf\u{00E9}", lastComponent: "a.txt"),
      "sub/a.txt", "directory NFD と root NFC を正準等価で一致させる")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/Users/caf\u{00E9}/sub", root: "/Users/cafe\u{0301}", lastComponent: "a.txt"),
      "sub/a.txt", "directory NFC と root NFD を正準等価で一致させる")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/Users/cafe\u{0301}", root: "/Users/caf\u{00E9}", lastComponent: "a.txt"),
      "a.txt", "NFC/NFD 混在の directory == root")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/g/フ\u{309A}ロシ\u{3099}ェクト/sub", root: "/g/プロジェクト", lastComponent: "a.txt"),
      "sub/a.txt", "濁点・半濁点を含む NFC/NFD 混在")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/repo", root: "/repo", lastComponent: "\u{0301}a"),
      "\u{0301}a", "先頭結合文字のファイル名を欠損させない")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/repo/\u{0301}a", root: "/repo", lastComponent: "f.txt"),
      "\u{0301}a/f.txt", "直後に結合文字が続くスラッシュで境界を壊さない")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/repo/\u{0600}", root: "/repo", lastComponent: "a"),
      "\u{0600}/a", "Prepend 結合文字に続くスラッシュで境界を壊さない")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/repo/dir\u{0600}", root: "/repo", lastComponent: "a"),
      "dir\u{0600}/a", "成分末尾の Prepend 結合文字を保つ")
    XCTAssertEqual(
      WindowController.worktreeRelativePath(
        directory: "/repo\u{0600}/sub", root: "/repo\u{0600}", lastComponent: "a"),
      "sub/a", "root 末尾が Prepend 結合文字でも配下を解決する")
  }

  func testWorktreeRelativePathRejectsPathsOutsideRootAndRelativeInputs() {
    struct OutsideCase {
      let directory: String
      let root: String
      let label: String
    }
    let outside = [
      OutsideCase(directory: "/other", root: "/repo", label: "別ディレクトリ"),
      OutsideCase(directory: "/", root: "/repo", label: "親ディレクトリ"),
      OutsideCase(directory: "/repo-other", root: "/repo", label: "接頭辞一致の兄弟ディレクトリ"),
      OutsideCase(directory: "/repo\u{0301}/sub", root: "/repo", label: "Extend 結合文字付き兄弟ディレクトリ"),
      OutsideCase(directory: "/repo\u{0600}/sub", root: "/repo", label: "Prepend 結合文字付き兄弟ディレクトリ"),
      OutsideCase(directory: "/repo", root: "/", label: "ルート直下は worktree 根にならない"),
      OutsideCase(directory: "/", root: "/", label: "ルート直下同士は worktree 根にならない"),
      OutsideCase(directory: "repo/sub", root: "/repo", label: "相対 directory は拒否"),
      OutsideCase(directory: "/repo/sub", root: "repo", label: "相対 root は拒否"),
      OutsideCase(directory: "repo", root: "repo", label: "相対パスの完全一致は拒否"),
    ]
    for entry in outside {
      XCTAssertNil(
        WindowController.worktreeRelativePath(
          directory: entry.directory, root: entry.root, lastComponent: "a.txt"),
        entry.label)
    }
  }

  func testOpenDiffPreservesLeadingBOMInFileName() throws {
    let repo = try TempGitRepo()
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(
      wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))

    for relative in ["\u{FEFF}a.txt", "\u{FEFF}.git"] {
      let result = wc.controlOpenDiff(tabId: tabId, path: relative, kind: .workingTree)
      guard case .success = result else { return XCTFail("\(result)") }
      XCTAssertEqual(
        MainActor.assumeIsolated { wc.faces(of: tab.group).editor.diff(on: .changes)?.id },
        EditorDiff.Key(root: repo.root, path: relative, kind: .workingTree))
    }
  }

  func testOpenDiffRejectsNulBeforeTabResolution() throws {
    let repo = try TempGitRepo()
    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(
      wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))
    MainActor.assumeIsolated { wc.faces(of: tab.group).editor.selectScreen(.files) }

    for bad in ["a.txt\0extra", "a.txt\0", "\0", "foo\0/../a.txt", ".git/config\0"] {
      for targetTab in [tabId, 999_999] {
        guard
          case .failure(let error) = wc.controlOpenDiff(
            tabId: targetTab, path: bad, kind: .workingTree)
        else { return XCTFail("NUL パスは拒否する: tab=\(targetTab) path=\(bad.debugDescription)") }
        XCTAssertEqual(error.code, -32602, "tab=\(targetTab) path=\(bad.debugDescription)")
        XCTAssertEqual(error.message, "invalid path: must not contain NUL")
      }
    }
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen, "NUL 拒否時はエディターを開かない")
    XCTAssertNil(
      MainActor.assumeIsolated { wc.faces(of: tab.group).editor.diff(on: .changes) }, "diff を開かない")
    XCTAssertEqual(
      MainActor.assumeIsolated { wc.faces(of: tab.group).editor.screen }, .files, "画面を変えない")
  }

  func testOpenDiffRejectsDotGitComponentsAcrossFormsSymlinksAndGitDirCwd() throws {
    let repo = try TempGitRepo()
    try FileManager.default.createSymbolicLink(
      atPath: repo.root + "/link", withDestinationPath: ".git")
    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed(
          "main",
          tabs: [
            TabState(cwd: repo.root, agent: nil, explicitTitle: nil),
            TabState(cwd: repo.root + "/.git", agent: nil, explicitTitle: nil),
          ])
      ])
    let tabs = try wc.session.controlListTabs(workspaceId: nil).get()
    let rootTabId = try XCTUnwrap(tabs[0]["tabId"] as? Int)
    let gitDirTabId = try XCTUnwrap(tabs[1]["tabId"] as? Int)
    let rootTab = try XCTUnwrap(wc.session.controlResolveTab(rootTabId))
    MainActor.assumeIsolated { wc.faces(of: rootTab.group).editor.selectScreen(.files) }

    struct ForbiddenCase {
      let tabId: Int
      let path: String
      let expectedRelative: String?
    }
    let forbidden = [
      ForbiddenCase(tabId: rootTabId, path: ".git", expectedRelative: ".git"),
      ForbiddenCase(tabId: rootTabId, path: ".git/", expectedRelative: ".git"),
      ForbiddenCase(tabId: rootTabId, path: ".git/config", expectedRelative: ".git/config"),
      ForbiddenCase(tabId: rootTabId, path: ".GIT", expectedRelative: ".GIT"),
      ForbiddenCase(tabId: rootTabId, path: ".GIT/config", expectedRelative: nil),
      ForbiddenCase(tabId: rootTabId, path: "sub/.git/config", expectedRelative: "sub/.git/config"),
      ForbiddenCase(tabId: rootTabId, path: "sub/.GIT/config", expectedRelative: "sub/.GIT/config"),
      ForbiddenCase(tabId: rootTabId, path: ".git/\u{0301}a", expectedRelative: ".git/\u{0301}a"),
      ForbiddenCase(tabId: rootTabId, path: "link/config", expectedRelative: ".git/config"),
      ForbiddenCase(tabId: rootTabId, path: "link/missing/a", expectedRelative: ".git/missing/a"),
      ForbiddenCase(tabId: gitDirTabId, path: "config", expectedRelative: ".git/config"),
    ]
    for entry in forbidden {
      guard
        case .failure(let error) = wc.controlOpenDiff(
          tabId: entry.tabId, path: entry.path, kind: .workingTree)
      else { return XCTFail(".git 成分は拒否する: \(entry.path.debugDescription)") }
      XCTAssertEqual(error.code, -32602, entry.path.debugDescription)
      if let expectedRelative = entry.expectedRelative {
        XCTAssertEqual(error.message, "invalid path: \(expectedRelative)", entry.path)
      } else {
        XCTAssertTrue(error.message.hasPrefix("invalid path: "), error.message)
      }
    }
    XCTAssertFalse(wc.faces(of: rootTab.group).view.isEditorOpen, "拒否時はエディターを開かない")
    XCTAssertNil(MainActor.assumeIsolated { wc.faces(of: rootTab.group).editor.diff(on: .changes) })
    XCTAssertEqual(MainActor.assumeIsolated { wc.faces(of: rootTab.group).editor.screen }, .files)

    guard
      case .success = wc.controlOpenDiff(tabId: gitDirTabId, path: "../a.txt", kind: .workingTree)
    else { return XCTFail(".git 配下 cwd でも親 worktree の通常ファイルは開ける") }
    XCTAssertEqual(
      MainActor.assumeIsolated { wc.faces(of: rootTab.group).editor.diff(on: .changes)?.id },
      EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree))
  }

  func testOpenDiffRejectsLinkedWorktreeDotGitFile() throws {
    let repo = try TempGitRepo()
    let linkedDir = TestScratch.caseDir.appendingPathComponent("linked-\(UUID().uuidString)")
    XCTAssertTrue(repo.git(["worktree", "add", "-q", "-b", "wt-diff", linkedDir.path]).isSuccess)
    defer { _ = repo.git(["worktree", "remove", "--force", linkedDir.path]) }
    let linkedRoot = GitWorktreeRoot.normalizedPath(linkedDir.path)
    var isDir: ObjCBool = false
    XCTAssertTrue(FileManager.default.fileExists(atPath: linkedRoot + "/.git", isDirectory: &isDir))
    XCTAssertFalse(isDir.boolValue, "前提: linked worktree の .git は通常ファイル")

    let wc = try restore(
      activeWorkspace: 0,
      [tabbed("main", tabs: [TabState(cwd: linkedRoot, agent: nil, explicitTitle: nil)])])
    let tabId = try XCTUnwrap(
      wc.session.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let tab = try XCTUnwrap(wc.session.controlResolveTab(tabId))

    guard
      case .failure(let error) = wc.controlOpenDiff(tabId: tabId, path: ".git", kind: .workingTree)
    else { return XCTFail("linked worktree の .git ファイルは拒否する") }
    XCTAssertEqual(error.code, -32602)
    XCTAssertEqual(error.message, "invalid path: .git")
    XCTAssertFalse(wc.faces(of: tab.group).view.isEditorOpen)
    XCTAssertNil(MainActor.assumeIsolated { wc.faces(of: tab.group).editor.diff(on: .changes) })

    guard case .success = wc.controlOpenDiff(tabId: tabId, path: "a.txt", kind: .workingTree) else {
      return XCTFail("対: linked worktree 内の通常ファイルは開ける")
    }
    XCTAssertEqual(
      MainActor.assumeIsolated { wc.faces(of: tab.group).editor.diff(on: .changes)?.id },
      EditorDiff.Key(root: linkedRoot, path: "a.txt", kind: .workingTree))
  }

  func testOpenDiffAcceptsLeadingCombiningMarkAndDotGitAncestorRepository() throws {
    let repo = try TempGitRepo()
    try repo.write("\u{0301}a", "comb\n")
    try repo.write("\u{0301}sub/b.txt", "comb-dir\n")

    let nestedDir = TestScratch.caseDir
      .appendingPathComponent(".git")
      .appendingPathComponent("repo-\(UUID().uuidString)", isDirectory: true)
    try TempGitRepo.place(at: nestedDir)
    let nestedRoot = GitWorktreeRoot.normalizedPath(nestedDir.path)

    let wc = try restore(
      activeWorkspace: 0,
      [
        tabbed(
          "main",
          tabs: [
            TabState(cwd: repo.root, agent: nil, explicitTitle: nil),
            TabState(cwd: nestedRoot, agent: nil, explicitTitle: nil),
          ])
      ])
    let tabs = try wc.session.controlListTabs(workspaceId: nil).get()
    let combTabId = try XCTUnwrap(tabs[0]["tabId"] as? Int)
    let nestedTabId = try XCTUnwrap(tabs[1]["tabId"] as? Int)
    let combTab = try XCTUnwrap(wc.session.controlResolveTab(combTabId))
    let nestedTab = try XCTUnwrap(wc.session.controlResolveTab(nestedTabId))

    for relative in ["\u{0301}a", "\u{0301}sub/b.txt"] {
      guard case .success = wc.controlOpenDiff(tabId: combTabId, path: relative, kind: .workingTree)
      else { return XCTFail("先頭結合文字のファイル名は受理する: \(relative.debugDescription)") }
      XCTAssertEqual(
        MainActor.assumeIsolated { wc.faces(of: combTab.group).editor.diff(on: .changes)?.id },
        EditorDiff.Key(root: repo.root, path: relative, kind: .workingTree),
        "先頭結合文字が欠損せず EditorDiff.Key に載る")
    }

    let nestedPath = nestedRoot + "/a.txt"
    guard
      case .success = wc.controlOpenDiff(tabId: nestedTabId, path: nestedPath, kind: .workingTree)
    else { return XCTFail("上位ディレクトリ名に .git を含むリポ内のファイルは受理する") }
    XCTAssertEqual(
      MainActor.assumeIsolated { wc.faces(of: nestedTab.group).editor.diff(on: .changes)?.id },
      EditorDiff.Key(root: nestedRoot, path: "a.txt", kind: .workingTree))
  }
}
