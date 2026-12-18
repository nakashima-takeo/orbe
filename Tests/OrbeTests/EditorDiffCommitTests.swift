import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コミット差分の出どころ（`EditorDiffCommit`）と `EditorDiffList.prepareToShow()` のファイル区画基準ガード。
///
/// 壊れると何が起きるか。初回コミットで親が無いのに失敗扱いになる、rename されたファイルの古い側が元パスではなく空になる、
/// バイナリ・不在パス・サブモジュールで誤った解決やクラッシュが起きる、未キャッシュコミット展開時（`files: []`＋`lead` →
/// 非同期 `setFiles`）に初回ファイル区画の色待ちが発火しない。
@MainActor
final class EditorDiffCommitTests: OrbeTestCase {
  /// 通常コミット（変更・追加・削除・rename）と初回コミット（`parent == nil`）の解決を実 git で検証する。
  func testCommitDiffResolvesInitialRenameAndDeletion() throws {
    let repo = try TempGitRepo()
    let initialOid = repo.head()

    let initialCommit = EditorDiff.CommitDiff(
      oid: initialOid, parent: nil, originalPath: nil, origin: .changes)
    let initialSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "a.txt", kind: .commit(initialCommit)),
      commit: initialCommit)
    guard case .revisions(let initialTexts, let initialSub) = waitResolution(initialSource) else {
      return XCTFail("初回コミットは .revisions になる")
    }
    XCTAssertNil(initialTexts.old)
    XCTAssertEqual(initialTexts.new, "one\n")
    XCTAssertFalse(initialSub)

    XCTAssertTrue(repo.git(["mv", "a.txt", "renamed.txt"]).isSuccess)
    try repo.write("renamed.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("added.txt", "added\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "second"]).isSuccess)
    let secondOid = repo.head()

    let renameCommit = EditorDiff.CommitDiff(
      oid: secondOid, parent: initialOid, originalPath: "a.txt", origin: .changes)
    let renameSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "renamed.txt", kind: .commit(renameCommit)),
      commit: renameCommit)
    guard case .revisions(let renameTexts, _) = waitResolution(renameSource) else {
      return XCTFail("rename は .revisions になる")
    }
    XCTAssertEqual(renameTexts.old, "one\n")
    XCTAssertEqual(renameTexts.new, "one\nTWO\nthree\nfour\n")

    XCTAssertTrue(repo.git(["rm", "-q", "added.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "delete added"]).isSuccess)
    let thirdOid = repo.head()
    let delCommit = EditorDiff.CommitDiff(
      oid: thirdOid, parent: secondOid, originalPath: nil, origin: .changes)
    let delSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "added.txt", kind: .commit(delCommit)),
      commit: delCommit)
    guard case .revisions(let delTexts, _) = waitResolution(delSource) else {
      return XCTFail("削除は .revisions になる")
    }
    XCTAssertEqual(delTexts.old, "added\n")
    XCTAssertNil(delTexts.new)
  }

  /// バイナリと両側不在パスはそれぞれ `.notText` / `.nowhere`（文言 `.editorDiffNowhereCommit`）になる。
  func testCommitDiffReportsBinaryAndNowhereUnavailable() throws {
    let repo = try TempGitRepo()
    let parentOid = repo.head()
    try Data([0x00, 0xFF, 0x10]).write(to: repo.url("bin.dat"))
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "binary"]).isSuccess)
    let commitOid = repo.head()

    let commit = EditorDiff.CommitDiff(
      oid: commitOid, parent: parentOid, originalPath: nil, origin: .changes)
    let binSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "bin.dat", kind: .commit(commit)),
      commit: commit)
    guard case .unavailable(.notText) = waitResolution(binSource) else {
      return XCTFail("バイナリは .unavailable(.notText)")
    }

    let missingSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "no-such.txt", kind: .commit(commit)),
      commit: commit)
    guard case .unavailable(.nowhere) = waitResolution(missingSource) else {
      return XCTFail("両側不在は .unavailable(.nowhere)")
    }
    XCTAssertEqual(
      EditorDiff.Unavailable.nowhere.notice(.commit(commit)), .editorDiffNowhereCommit)
  }

  /// コミット差分の純関数 `EditorDiff.resolution(old:new:)` はサブモジュールと置換を正しく扱う。
  func testSharedResolutionHandlesSubmoduleAndReplacement() {
    let subOld = GitVersionText.submodule("1111111")
    let subNew = GitVersionText.submodule("2222222")
    if case .revisions(let texts, let isSub) = EditorDiff.resolution(old: subOld, new: subNew) {
      XCTAssertEqual(texts.old, "Subproject commit 1111111")
      XCTAssertEqual(texts.new, "Subproject commit 2222222")
      XCTAssertTrue(isSub)
    } else {
      XCTFail("サブモジュール同士は .revisions(isSubmodule: true)")
    }

    let fileData = GitVersionText.present(Data("hello\n".utf8))
    if case .revisionsReplacing(let texts, let isSub) = EditorDiff.resolution(
      old: fileData, new: subNew)
    {
      XCTAssertEqual(texts.old, "hello\n")
      XCTAssertEqual(texts.new, "Subproject commit 2222222")
      XCTAssertTrue(isSub)
    } else {
      XCTFail("ファイルとサブモジュールの置換は .revisionsReplacing(isSubmodule: true)")
    }
  }

  /// `RootFiles` の git 判定が未完了のまま要求されても `.wait` で待ち、解決後に自動で読み込みまたは失敗へ確定する。
  func testCommitDiffWaitsForRootFilesResolutionAndFailsOutsideGit() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let files = RootFiles(root: repo.root)
    XCTAssertFalse(files.isResolved, "前提: 初期状態では RootFiles 未解決")

    let commit = EditorDiff.CommitDiff(oid: oid, parent: nil, originalPath: nil, origin: .changes)
    let source = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "a.txt", kind: .commit(commit)),
      commit: commit, files: files)
    var changes = 0
    source.onChange = { _ in changes += 1 }
    guard case .wait = source.resolve() else {
      return XCTFail("RootFiles 未解決のうちは .wait を返す")
    }
    XCTAssertFalse(source.isCaughtUp)

    pumpMain(until: { source.isCaughtUp }, "RootFiles 解決後にコミット版が自動で読み込まれる")
    XCTAssertGreaterThanOrEqual(changes, 1)
    guard case .revisions(let texts, _) = source.resolve() else {
      return XCTFail("解決後は .revisions になる")
    }
    XCTAssertNil(texts.old)
    XCTAssertEqual(texts.new, "one\n")

    // 壊れた .git ファイルでは非同期の GitRepo.open が nil を返し、rootFilesDidResolve で失敗へ確定する。
    let brokenGitDir = TestScratch.caseDir.appendingPathComponent(
      "commit-broken-git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: brokenGitDir, withIntermediateDirectories: true)
    try Data("not a gitdir\n".utf8).write(to: brokenGitDir.appendingPathComponent(".git"))
    let brokenFiles = RootFiles(root: brokenGitDir.path)
    XCTAssertFalse(brokenFiles.isResolved, "前提: .git があれば非同期解決になる")

    let brokenSource = EditorDiffCommit(
      id: EditorDiff.Key(root: brokenGitDir.path, path: "a.txt", kind: .commit(commit)),
      commit: commit, files: brokenFiles)
    var brokenChanges = 0
    brokenSource.onChange = { _ in brokenChanges += 1 }
    guard case .wait = brokenSource.resolve() else {
      return XCTFail("非同期解決の完了前は .wait を返す")
    }
    pumpMain(until: { brokenSource.isCaughtUp }, "GitRepo.open 失敗後に .unavailable(.failed) で確定する")
    XCTAssertEqual(brokenChanges, 1)
    guard case .unavailable(.failed) = brokenSource.resolve() else {
      return XCTFail("GitRepo.open 失敗後は .unavailable(.failed) になる")
    }

    // 非 git ディレクトリは同期に解決済みとなり、初回 resolve() で即座に .unavailable(.failed) になる。
    let nonGitDir = TestScratch.caseDir.appendingPathComponent("commit-nongit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: nonGitDir, withIntermediateDirectories: true)
    let nonGitFiles = RootFiles(root: nonGitDir.path)
    XCTAssertTrue(nonGitFiles.isResolved)
    let nonGitSource = EditorDiffCommit(
      id: EditorDiff.Key(root: nonGitDir.path, path: "a.txt", kind: .commit(commit)),
      commit: commit, files: nonGitFiles)
    guard case .unavailable(.failed) = nonGitSource.resolve() else {
      return XCTFail("非 git では同期に .unavailable(.failed) になる")
    }
    XCTAssertTrue(nonGitSource.isCaughtUp)
  }

  /// 解決済みの `EditorDiffCommit` および `endWatching()` 後の未解決 `EditorDiffCommit` は `RootFiles` を強参照・観測せず、
  /// `beginWatching()` で未解決待機を再開できる。
  func testCommitDiffReleasesRootFilesWhenResolvedOrStoppedWatching() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let commit = EditorDiff.CommitDiff(oid: oid, parent: nil, originalPath: nil, origin: .changes)
    let source = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "a.txt", kind: .commit(commit)), commit: commit)

    // init 直後は RootFiles を保持しない。
    weak var initialService: RootFiles?
    autoreleasepool {
      let strong = RootFiles.shared(for: repo.root)
      initialService = strong
      XCTAssertNotNil(initialService)
    }
    XCTAssertNil(initialService, "init 直後の EditorDiffCommit は RootFiles を保持しない")

    // 未解決待ち中に endWatching() すると即座に RootFiles を手放す。
    weak var waitingService: RootFiles?
    autoreleasepool {
      source.beginWatching()
      guard case .wait = source.resolve() else {
        return XCTFail("未解決中は .wait を返す")
      }
      waitingService = RootFiles.shared(for: repo.root)
      XCTAssertNotNil(waitingService, "前提: 未解決待ち中は RootFiles を保持する")
      source.endWatching()
    }
    XCTAssertNil(waitingService, "endWatching() で未解決待ちの RootFiles を同期的に即手放す")
    XCTAssertFalse(source.isCaughtUp)

    // beginWatching() で待機を再開して解決でき、解決後は RootFiles を保持しない。
    source.beginWatching()
    pumpMain(until: { source.isCaughtUp }, "beginWatching() で待機再開しコミット版を解決する")
    guard case .revisions(let texts, _) = source.resolve() else {
      return XCTFail("解決後は .revisions になる")
    }
    XCTAssertEqual(texts.new, "one\n")

    weak var resolvedService: RootFiles?
    autoreleasepool {
      let strong = RootFiles.shared(for: repo.root)
      resolvedService = strong
      XCTAssertNotNil(resolvedService)
    }
    XCTAssertNil(resolvedService, "解決済みの EditorDiffCommit は RootFiles を保持し続けない")
  }

  /// 未キャッシュコミット展開時（`files: []`＋先頭 `lead` → 非同期 `setFiles`）に、`prepareToShow()` が
  /// 先頭 `lead` だけの間は `firstShow` を確定せず、ファイル区画が入った初回に一括用意と色待ちを確定する。
  func testPrepareToShowWaitsUntilFileSectionIsVisible() throws {
    let repo = try TempGitRepo()
    let store = CommitDetailStore(root: repo.root)
    defer { store.invalidate() }
    let summary = CommitSummary(
      oid: repo.head(), subject: "initial", author: "A", authoredAt: nil, isMerge: false,
      isUnpushed: false)
    let lead = CommitOverviewZone(
      summary: summary, store: store, isUnpushed: { false }, language: { .ja })
    let surfaces = EditorSurfaces(queriesRoot: nil)
    let list = try EditorDiffList(
      shape: .files, lead: lead, files: [], usesActionGutter: false, surfaces: surfaces,
      documentStack: { _ in preconditionFailure("commit diff uses revisions") },
      makeDiff: { key in
        try EditorDiff(
          id: key,
          documents: EditorDiff.Documents(
            open: { _ in preconditionFailure("commit diff uses revisions") }, switched: { _ in }),
          surfaces: surfaces)
      })
    defer { list.close() }
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = list.stack.view
    holdUntilTestEnds(window)
    list.stack.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    list.stack.view.layoutSubtreeIfNeeded()
    list.present(.inline, widths: DiffSideSplit.Widths(left: 400, right: 400))
    list.prepareToShow()
    XCTAssertFalse(list.stack.visibleSections.isEmpty, "前提: 先頭 lead は見えている")
    XCTAssertNil(list.firstShow, "先頭 lead のみ見えている間は firstShow を確定しない")

    let fileKey = EditorDiff.Key(
      root: repo.root, path: "a.txt",
      kind: .commit(
        EditorDiff.CommitDiff(oid: repo.head(), parent: nil, originalPath: nil, origin: .changes)))
    list.setFiles([fileKey])
    list.prepareToShow()
    XCTAssertNotNil(list.firstShow, "ファイル区画が入って見えた初回で firstShow が確定する")
    XCTAssertEqual(list.firstShow?.keys, [fileKey])
    XCTAssertFalse(list.usesActionGutter)
    XCTAssertEqual(list.prepared[fileKey]?.usesStageGutter, false)
  }

  private func waitResolution(_ source: EditorDiffCommit) -> EditorDiff.Resolution {
    var latest = source.resolve()
    if !source.isCaughtUp {
      source.onChange = { _ in latest = source.resolve() }
      pumpMain(until: { source.isCaughtUp }, "コミット版の解決")
      latest = source.resolve()
    }
    return latest
  }
}
