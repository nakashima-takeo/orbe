import CryptoKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `GitRepo` 部分操作の境界条件・安全検査テスト——末尾改行なし・空ファイル・UTF-8 BOM（0 行目挿入/置換/削除・
/// 片側 BOM）・NFD パス（`core.precomposeunicode` true/false）・競合/対象外（親ディレクトリ symlink 含む）/期待不一致。
extension GitRepoPartialTests {
  func testNoTrailingNewlineEmptyFileAndUTF8BOM() throws {
    let git = try repo.open()
    let bom = Data([0xEF, 0xBB, 0xBF])

    // 末尾改行なし + BOM 付きファイルの 0 行目挿入・置換・削除でも BOM が二重混入・消失しない。
    try (bom + Data("a\nb".utf8)).write(to: repo.url("bom.txt"))
    XCTAssertTrue(repo.git(["add", "bom.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "bom"]).isSuccess)
    try (bom + Data("head\na\nB".utf8)).write(to: repo.url("bom.txt"))
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "bom.txt", expectedIndex: .blob(oid: indexOid("bom.txt")),
          expectedWorktree: .digest(try fileDigest("bom.txt")), selection: .init(newLines: [0]))))
    XCTAssertEqual(indexRawBytes("bom.txt"), bom + Data("head\na\nb".utf8))

    // 0 行目の置換を部分ステージし、続けて 0 行目挿入を部分解除しても BOM は先頭 1 個のまま。
    try (bom + Data("HEAD\na\nB".utf8)).write(to: repo.url("bom.txt"))
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "bom.txt", expectedIndex: .blob(oid: indexOid("bom.txt")),
          expectedWorktree: .digest(try fileDigest("bom.txt")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertEqual(indexRawBytes("bom.txt"), bom + Data("HEAD\na\nb".utf8))
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "bom.txt", originalPath: nil, expectedHead: .blob(oid: headOid("bom.txt")),
          expectedIndex: .blob(oid: indexOid("bom.txt")), selection: .init(newLines: [0]))))
    XCTAssertEqual(indexRawBytes("bom.txt"), bom + Data("a\nb".utf8))

    // 未追跡の BOM 付きファイルの 1 行目だけ破棄しても BOM が消えない。
    try (bom + Data("first\nsecond\n".utf8)).write(to: repo.url("u-bom.txt"))
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "u-bom.txt", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("u-bom.txt")),
          selection: .init(newLines: [0]))))
    XCTAssertEqual(try Data(contentsOf: repo.url("u-bom.txt")), bom + Data("second\n".utf8))

    // 0 バイト空ファイル: 未追跡ステージと空ファイルへの行追加ステージ。
    try Data().write(to: repo.url("empty.txt"))
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "empty.txt", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("empty.txt")), selection: .init(newLines: [0]))))
    XCTAssertEqual(indexRawBytes("empty.txt"), Data())
    try repo.write("empty.txt", "one\ntwo\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "empty.txt", expectedIndex: .blob(oid: indexOid("empty.txt")),
          expectedWorktree: .digest(try fileDigest("empty.txt")), selection: .init(newLines: [0]))))
    XCTAssertEqual(indexRawBytes("empty.txt"), Data("one\n".utf8))
  }

  /// 片側のみ UTF-8 BOM がある場合、0 行目を含まない選択は基準側の BOM を保ち、0 行目を含む選択は相手側の BOM を採る。
  func testOneSidedBOMPreservesOrTransfersBOMByFirstLineSelection() throws {
    let git = try repo.open()
    let bom = Data([0xEF, 0xBB, 0xBF])
    try (bom + Data("first\nmid\nlast\n".utf8)).write(to: repo.url("one-bom.txt"))
    XCTAssertTrue(repo.git(["add", "one-bom.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "bom"]).isSuccess)

    // 作業ツリー側で BOM を落とし 0 行目と 2 行目を編集（別ハンクに分かれる）。
    try Data("FIRST\nmid\nLAST\n".utf8).write(to: repo.url("one-bom.txt"))

    // 2 行目だけのステージ: 0 行目を選んでいないため index の BOM を維持する。
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "one-bom.txt", expectedIndex: .blob(oid: indexOid("one-bom.txt")),
          expectedWorktree: .digest(try fileDigest("one-bom.txt")),
          selection: .init(oldLines: [2], newLines: [2]))))
    XCTAssertEqual(indexRawBytes("one-bom.txt"), bom + Data("first\nmid\nLAST\n".utf8))

    // 2 行目だけの破棄: 作業ツリーは BOM 無し・index は BOM あり。0 行目未選択なので BOM 無しを保つ。
    try Data("FIRST\nmid\nTHIRD\n".utf8).write(to: repo.url("one-bom.txt"))
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "one-bom.txt", expectedIndex: .blob(oid: indexOid("one-bom.txt")),
          expectedWorktree: .digest(try fileDigest("one-bom.txt")),
          selection: .init(oldLines: [2], newLines: [2]))))
    XCTAssertEqual(try Data(contentsOf: repo.url("one-bom.txt")), Data("FIRST\nmid\nLAST\n".utf8))

    // 0 行目の破棄: index 側の BOM を採用して作業ツリーへ BOM が戻る。
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "one-bom.txt", expectedIndex: .blob(oid: indexOid("one-bom.txt")),
          expectedWorktree: .digest(try fileDigest("one-bom.txt")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertEqual(
      try Data(contentsOf: repo.url("one-bom.txt")), bom + Data("first\nmid\nLAST\n".utf8))

    // 再度作業ツリーで BOM を落とし 0 行目をステージすると index 側の BOM が外れる。
    try Data("FIRST\nmid\nLAST\n".utf8).write(to: repo.url("one-bom.txt"))
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "one-bom.txt", expectedIndex: .blob(oid: indexOid("one-bom.txt")),
          expectedWorktree: .digest(try fileDigest("one-bom.txt")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertEqual(indexRawBytes("one-bom.txt"), Data("FIRST\nmid\nLAST\n".utf8))
  }

  func testNFDPathRespectsPrecomposeUnicodeTrueAndFalse() throws {
    let nfd = "\u{304B}\u{3099}.txt"
    let nfc = "\u{304C}.txt"
    let git = try repo.open()

    // precomposeunicode=true: 未追跡 NFD を NFC で index 登録し分裂させない。追跡後の解除も通る。
    XCTAssertTrue(repo.git(["config", "core.precomposeunicode", "true"]).isSuccess)
    try repo.write(nfd, "one\ntwo\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: nfd, expectedIndex: .absent, expectedWorktree: .digest(try fileDigest(nfd)),
          selection: .init(newLines: [0]))))
    XCTAssertTrue(repo.git(["ls-files", "-s", "-z"]).stdout.range(of: Data(nfc.utf8)) != nil)
    XCTAssertFalse(repo.git(["status", "--porcelain"]).stdoutText.contains("??"))
    XCTAssertEqual(indexText(nfc), "one\n")
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: nfd, originalPath: nil, expectedHead: .absent,
          expectedIndex: .blob(oid: indexOid(nfc)), selection: .init(newLines: [0]))))
    XCTAssertTrue(repo.git(["ls-files", "-s", "-z"]).stdout.range(of: Data(nfc.utf8)) == nil)

    // precomposeunicode=false: NFD のバイト列のまま index へ登録する。
    XCTAssertTrue(repo.git(["config", "core.precomposeunicode", "false"]).isSuccess)
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: nfd, expectedIndex: .absent, expectedWorktree: .digest(try fileDigest(nfd)),
          selection: .init(newLines: [0]))))
    XCTAssertTrue(repo.git(["ls-files", "-s", "-z"]).stdout.range(of: Data(nfd.utf8)) != nil)

    // precomposeunicode=true: CJK 互換漢字（U+FA19 `神`）は UTF-8-MAC 変換で `神`（U+795E）へ化けず分裂しない。
    XCTAssertTrue(repo.git(["config", "core.precomposeunicode", "true"]).isSuccess)
    let compatName = "\u{FA19}.txt"
    let canonicalName = "\u{795E}.txt"
    try repo.write(compatName, "one\ntwo\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: compatName, expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest(compatName)),
          selection: .init(newLines: [0]))))
    let lsAfterCompat = repo.git(["ls-files", "-s", "-z"]).stdout
    XCTAssertTrue(lsAfterCompat.range(of: Data(compatName.utf8)) != nil)
    XCTAssertNil(lsAfterCompat.range(of: Data(canonicalName.utf8)))
    XCTAssertFalse(repo.git(["status", "--porcelain"]).stdoutText.contains("?? \(compatName)"))
  }

  /// 4 バイト絵文字で `UTF-8-MAC` が `EILSEQ` を返す成分のみ元成分を維持し、別成分の NFD は個別に NFC 化する。
  func testPrecomposeUTF8MacNormalizesPerComponentWithEmojiAndNFDDir() throws {
    let git = try repo.open()
    XCTAssertTrue(repo.git(["config", "core.precomposeunicode", "true"]).isSuccess)

    let emojiName = "\u{304B}\u{3099}\u{1F600}.txt"
    XCTAssertTrue(GitRepo.precomposeUTF8Mac(emojiName).utf8Equals(emojiName))
    let nfdDirEmojiFile = "\u{304B}\u{3099}/\u{1F600}.txt"
    let nfcDirEmojiFile = "\u{304C}/\u{1F600}.txt"
    XCTAssertTrue(GitRepo.precomposeUTF8Mac(nfdDirEmojiFile).utf8Equals(nfcDirEmojiFile))
    let emojiDirNfdFile = "\u{1F600}/\u{304B}\u{3099}.txt"
    let emojiDirNfcFile = "\u{1F600}/\u{304C}.txt"
    XCTAssertTrue(GitRepo.precomposeUTF8Mac(emojiDirNfdFile).utf8Equals(emojiDirNfcFile))

    try repo.write(emojiName, "hi\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: emojiName, expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest(emojiName)),
          selection: .init(newLines: [0]))))
    XCTAssertTrue(repo.git(["ls-files", "-s", "-z"]).stdout.range(of: Data(emojiName.utf8)) != nil)

    try repo.write(nfdDirEmojiFile, "one\ntwo\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: nfdDirEmojiFile, expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest(nfdDirEmojiFile)),
          selection: .init(newLines: [0]))))
    XCTAssertTrue(
      repo.git(["ls-files", "-s", "-z"]).stdout.range(of: Data(nfcDirEmojiFile.utf8)) != nil)
    let statusZ = repo.git(["status", "--porcelain", "-z", "-uall"]).stdout
    XCTAssertNotNil(statusZ.range(of: Data("AM \(nfcDirEmojiFile)".utf8)))
    XCTAssertNil(statusZ.range(of: Data("?? \(nfcDirEmojiFile)".utf8)))
    XCTAssertNil(statusZ.range(of: Data("?? \(nfdDirEmojiFile)".utf8)))
  }

  func testUnsupportedTypesConflictsAndInitialMismatchesAreRejectedWithoutTouchingState() throws {
    try repo.addSubmodule("sub")
    try Data([0xFF, 0xFE, 0x00]).write(to: repo.url("bin.dat"))
    XCTAssertTrue(repo.git(["add", "bin.dat"]).isSuccess)
    try FileManager.default.createSymbolicLink(
      atPath: repo.root + "/link.txt", withDestinationPath: "a.txt")
    XCTAssertTrue(repo.git(["add", "link.txt"]).isSuccess)

    let outsideDir = TestScratch.caseDir.appendingPathComponent("sym-out-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
    let outsideFile = outsideDir.appendingPathComponent("secret.txt")
    let secret = Data("do-not-touch\n".utf8)
    try secret.write(to: outsideFile)
    try FileManager.default.createSymbolicLink(
      atPath: repo.root + "/symdir", withDestinationPath: outsideDir.path)

    let git = try repo.open()
    let sel = LinePatch.Selection(newLines: [0])
    let secretDigest = GitPartialExpectedWorktree.digest(Data(SHA256.hash(data: secret)))
    let binOid = GitPartialExpectedBlob.blob(oid: indexOid("bin.dat"))
    let linkOid = GitPartialExpectedBlob.blob(oid: indexOid("link.txt"))
    let binDigest = GitPartialExpectedWorktree.digest(try fileDigest("bin.dat"))

    // サブモジュール・自身 symlink・親ディレクトリ symlink・非 UTF-8 は .unsupportedForPartial。
    let stageReqs: [GitPartialStage] = [
      .init(path: "sub", expectedIndex: .absent, expectedWorktree: .absent, selection: sel),
      .init(path: "link.txt", expectedIndex: .absent, expectedWorktree: .absent, selection: sel),
      .init(
        path: "symdir/secret.txt", expectedIndex: .absent, expectedWorktree: secretDigest,
        selection: sel),
      .init(path: "bin.dat", expectedIndex: binOid, expectedWorktree: binDigest, selection: sel),
    ]
    for req in stageReqs {
      XCTAssertEqual(runStage(git, req), .unsupportedForPartial, req.path)
    }
    XCTAssertEqual(
      runDiscard(
        git,
        .init(
          path: "symdir/secret.txt", expectedIndex: .absent, expectedWorktree: secretDigest,
          selection: sel)),
      .unsupportedForPartial)
    XCTAssertEqual(try String(contentsOf: outsideFile, encoding: .utf8), "do-not-touch\n")
    for (path, idx) in [("link.txt", linkOid), ("bin.dat", binOid)] {
      XCTAssertEqual(
        runUnstage(
          git,
          .init(
            path: path, originalPath: nil, expectedHead: .absent, expectedIndex: idx,
            selection: sel)),
        .unsupportedForPartial, path)
    }
  }

  func testInitialExpectationMismatchesAndConflictsRejectCleanly() throws {
    let git = try repo.open()
    let origIndexOid = indexOid("a.txt")
    try repo.write("a.txt", "changed\n")
    let staleDigest = Data(SHA256.hash(data: Data("unsaved-other\n".utf8)))
    let dummyOid = "0000000000000000000000000000000000000000"

    // index / worktree / HEAD の期待値不一致はいずれも .contentMismatch で index を触らない。
    XCTAssertEqual(
      runStage(
        git,
        GitPartialStage(
          path: "a.txt", expectedIndex: .blob(oid: dummyOid),
          expectedWorktree: .digest(try fileDigest("a.txt")),
          selection: .init(oldLines: [0], newLines: [0]))),
      .contentMismatch)
    XCTAssertEqual(
      runStage(
        git,
        GitPartialStage(
          path: "a.txt", expectedIndex: .blob(oid: origIndexOid),
          expectedWorktree: .digest(staleDigest), selection: .init(oldLines: [0], newLines: [0]))),
      .contentMismatch)
    XCTAssertEqual(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "a.txt", originalPath: nil, expectedHead: .blob(oid: dummyOid),
          expectedIndex: .blob(oid: origIndexOid), selection: .init(oldLines: [0], newLines: [0]))),
      .contentMismatch)
    XCTAssertEqual(indexOid("a.txt"), origIndexOid)

    // 競合中（unmerged）→ .conflictsRemain。
    XCTAssertTrue(repo.git(["checkout", "-qb", "other"]).isSuccess)
    try repo.write("a.txt", "other\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "other"]).isSuccess)
    XCTAssertTrue(repo.git(["checkout", "-q", "main"]).isSuccess)
    try repo.write("a.txt", "main\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "main"]).isSuccess)
    XCTAssertFalse(repo.git(["merge", "other"]).isSuccess)
    XCTAssertEqual(
      runStage(
        git,
        GitPartialStage(
          path: "a.txt", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("a.txt")), selection: .init(newLines: [0]))),
      .conflictsRemain)
  }
}
