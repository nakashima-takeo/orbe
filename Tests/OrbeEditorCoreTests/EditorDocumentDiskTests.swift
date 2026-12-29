import CryptoKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

@MainActor
final class EditorDocumentDiskTests: XCTestCase {
  private let registry = LanguageRegistry(queriesRoot: Queries.root)
  private func temp(_ name: String, _ text: String) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func open(_ url: URL) throws -> (EditorDocument, FakeTextSurface) {
    let contents = try EditorDocument.read(url)
    let surface = FakeTextSurface(text: contents.text)
    return (
      EditorDocument(url: url, contents: contents, surface: surface, registry: registry), surface
    )
  }

  func testExternalChangeReplacesACleanDocument() throws {
    let url = try temp("a.txt", "old\n")
    let (document, surface) = try open(url)
    var diskChanges: [Bool] = []
    document.onDiskChange = { diskChanges.append($0) }
    var dirtyChanges: [Bool] = []
    document.onDirtyChange = { dirtyChanges.append($0) }

    try Data("new\n".utf8).write(to: url)
    document.reconcileWithDisk()
    XCTAssertEqual(surface.text, "new\n")
    XCTAssertFalse(document.isDirty, "差し替えは未保存にしない")
    XCTAssertEqual(dirtyChanges, [], "差し替えの途中でも未保存は立たない")
    XCTAssertFalse(document.isDiskChanged)
    XCTAssertEqual(diskChanges, [], "印は立たない")
    XCTAssertEqual(surface.undoBoundaries, 1, "差し替えは undo の区切り")
    XCTAssertEqual(
      document.text.substring(NSRange(location: 0, length: document.text.length)), "new\n",
      "写しは差し替えに追従する")

    document.reconcileWithDisk()
    XCTAssertEqual(surface.undoBoundaries, 1, "同じ内容なら何もしない")

    surface.replace(NSRange(location: 0, length: 3), with: "old")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertTrue(document.isDirty, "差し替える前の本文へ戻すと未保存")
    surface.replace(NSRange(location: 0, length: 3), with: "new")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertFalse(document.isDirty, "差し替えた本文に戻れば解ける")
  }

  func testExternalChangeMarksADirtyDocumentAndBlocksSave() throws {
    let url = try temp("b.txt", "old\n")
    let (document, surface) = try open(url)
    surface.replace(NSRange(location: 0, length: 0), with: "mine ")
    var diskChanges: [Bool] = []
    document.onDiskChange = { diskChanges.append($0) }

    try Data("theirs\n".utf8).write(to: url)
    document.reconcileWithDisk()
    XCTAssertEqual(surface.text, "mine old\n", "本文はそのまま")
    XCTAssertTrue(document.isDiskChanged)
    XCTAssertEqual(diskChanges, [true])

    XCTAssertThrowsError(try document.save()) { error in
      XCTAssertEqual(error as? EditorDocumentError, .diskChanged(url))
    }
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "theirs\n", "ディスクは変わらない")
    XCTAssertTrue(document.isDirty)

    try document.save(force: true)
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "mine old\n")
    XCTAssertFalse(document.isDiskChanged)
    XCTAssertFalse(document.isDirty)
    XCTAssertEqual(diskChanges, [true, false])
  }

  func testRevertingAMarkedDocumentTakesTheExternalChange() throws {
    let url = try temp("h.txt", "old\n")
    let (document, surface) = try open(url)
    surface.replace(NSRange(location: 0, length: 0), with: "x")
    try Data("theirs\n".utf8).write(to: url)
    document.reconcileWithDisk()
    XCTAssertTrue(document.isDiskChanged, "前提: 未保存なので印が立つ")

    surface.replace(NSRange(location: 0, length: 1), with: "")
    XCTAssertTrue(document.isDiskChanged, "比べ終わるまでは未保存のまま")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(surface.text, "theirs\n")
    XCTAssertFalse(document.isDiskChanged)
    XCTAssertFalse(document.isDirty)
  }

  func testAnExternalWriteOfTheEditedTextIsAccepted() throws {
    let url = try temp("i.txt", "old\n")
    let (document, surface) = try open(url)
    surface.replace(NSRange(location: 0, length: 0), with: "x")
    var diskChanges: [Bool] = []
    document.onDiskChange = { diskChanges.append($0) }

    try Data("xold\n".utf8).write(to: url)
    document.reconcileWithDisk()
    XCTAssertEqual(surface.text, "xold\n")
    XCTAssertFalse(document.isDirty)
    XCTAssertFalse(document.isDiskChanged)
    XCTAssertEqual(diskChanges, [])
    XCTAssertEqual(surface.undoBoundaries, 0, "本文に触れない")

    surface.replace(NSRange(location: 0, length: 1), with: "")
    try Data("theirs\n".utf8).write(to: url)
    document.reconcileWithDisk()
    XCTAssertTrue(document.isDiskChanged, "受け入れた内容が比べる底になる")
  }

  func testSaveChecksTheDiskWithoutWaitingForAWatcherAndTheMarkClearsWhenRestored() throws {
    let url = try temp("c.txt", "old\n")
    let (document, surface) = try open(url)

    try Data("theirs\n".utf8).write(to: url)
    try document.save()
    XCTAssertEqual(surface.text, "theirs\n", "未編集なら差し替わる")
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "theirs\n")
    XCTAssertFalse(document.isDiskChanged)
    XCTAssertFalse(document.isDirty)

    try Data("old\n".utf8).write(to: url)
    document.reconcileWithDisk()
    surface.replace(NSRange(location: 0, length: 0), with: "x")

    try Data("theirs\n".utf8).write(to: url)
    XCTAssertFalse(document.isDiskChanged, "まだ照合していない")
    XCTAssertThrowsError(try document.save())
    XCTAssertTrue(document.isDiskChanged, "保存の直前の照合で印が立つ")

    try Data("old\n".utf8).write(to: url)
    document.reconcileWithDisk()
    XCTAssertFalse(document.isDiskChanged, "元の内容に戻れば印は消える")
    try document.save()
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "xold\n")
  }

  func testSameContentOwnSaveAndDeletionAreNotExternalChanges() throws {
    let url = try temp("d.txt", "same\n")
    let (document, surface) = try open(url)
    try Data("same\n".utf8).write(to: url)
    document.reconcileWithDisk()
    XCTAssertFalse(document.isDiskChanged)
    XCTAssertEqual(surface.undoBoundaries, 0, "同じ内容なら差し替えない")

    surface.replace(NSRange(location: 0, length: 0), with: "a")
    try document.save()
    document.reconcileWithDisk()
    XCTAssertFalse(document.isDiskChanged, "自分の保存は外部変更ではない")
    XCTAssertEqual(surface.text, "asame\n")

    surface.replace(NSRange(location: 0, length: 0), with: "b")
    try FileManager.default.removeItem(at: url)
    document.reconcileWithDisk()
    XCTAssertFalse(document.isDiskChanged, "消えていれば印は立たない")
    try document.save()
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "basame\n", "作り直す")
  }

  func testNonUTF8ExternalWriteMarksTheDocumentAndBlocksSave() throws {
    let url = try temp("f.txt", "text\n")
    let (document, surface) = try open(url)
    let bytes = Data([0x82, 0xA0, 0x82, 0xA2, 0x0A])

    try bytes.write(to: url)
    document.reconcileWithDisk()
    XCTAssertTrue(document.isDiskChanged, "未編集でも差し替えられないので印が立つ")
    XCTAssertEqual(surface.text, "text\n", "本文はそのまま")
    XCTAssertThrowsError(try document.save()) { error in
      XCTAssertEqual(error as? EditorDocumentError, .diskChanged(url))
    }
    XCTAssertEqual(try Data(contentsOf: url), bytes, "ディスクは変わらない")

    surface.replace(NSRange(location: 0, length: 0), with: "x")
    XCTAssertThrowsError(try document.save(), "未保存でも同じ")
    try document.save(force: true)
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "xtext\n")
    XCTAssertFalse(document.isDiskChanged)
  }

  func testUTF8BOMIsPreservedAcrossSave() throws {
    let bom = Data([0xEF, 0xBB, 0xBF])
    let url = try temp("bom.txt", "")
    try (bom + Data("hello\n".utf8)).write(to: url)
    let (document, surface) = try open(url)
    XCTAssertEqual(surface.text, "hello\n", "本文に BOM は含めない")

    surface.replace(NSRange(location: 0, length: 0), with: "x")
    document.reconcileWithDisk()
    XCTAssertFalse(document.isDiskChanged, "開いた直後: ディスクの姿は BOM を含むバイト列で取る")

    try document.save(force: true)
    XCTAssertEqual(try Data(contentsOf: url), bom + Data("xhello\n".utf8), "BOM は残る")
    surface.replace(NSRange(location: 0, length: 0), with: "y")
    document.reconcileWithDisk()
    XCTAssertFalse(document.isDiskChanged, "自分の保存は外部変更ではない（保存が置く姿も書いたバイト列）")
    try document.save()
    XCTAssertEqual(try Data(contentsOf: url), bom + Data("yxhello\n".utf8))

    let plain = try temp("plain.txt", "hi\n")
    let (plainDocument, _) = try open(plain)
    try plainDocument.save()
    XCTAssertEqual(try Data(contentsOf: plain), Data("hi\n".utf8), "無かった BOM は足さない")
    try (bom + Data("hi\n".utf8)).write(to: plain)
    plainDocument.reconcileWithDisk()
    XCTAssertFalse(plainDocument.isDiskChanged, "BOM だけの変化も受け入れる（本文は同じ）")
    try plainDocument.save()
    XCTAssertEqual(try Data(contentsOf: plain), bom + Data("hi\n".utf8), "外のツールが足した BOM に倣う")
  }

  func testReplacingFromDiskKeepsTheRolesOfTheUnchangedText() throws {
    let source = (1...50).map { "let value\($0) = \($0)\n" }.joined()
    let url = try temp("r.swift", source)
    let (document, _) = try open(url)
    XCTAssertTrue(document.waitUntilCaughtUp())
    let all = NSRange(location: 0, length: document.text.length)
    let before = document.roles.roles(in: all)
    XCTAssertFalse(before.isEmpty, "前提: 色が付いている")
    var edits: [TextEdit] = []
    document.onTextChange = { edits.append(contentsOf: $0.map(\.edit)) }

    try Data(source.replacingOccurrences(of: "value25 = 25", with: "value25 = 99").utf8).write(
      to: url)
    document.reconcileWithDisk()
    let changed = (source as NSString).range(of: "25\n", options: .backwards)
    XCTAssertEqual(edits.map(\.range), [NSRange(location: changed.location, length: 2)], "変わった区間だけ")
    XCTAssertEqual(document.roles.roles(in: all), before, "差し替えの直後も役割は残る")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(
      document.text.substring(all),
      source.replacingOccurrences(of: "value25 = 25", with: "value25 = 99"))
  }

  func testReplacingFromDiskKeepsSurrogatePairsWholeInTheCopy() throws {
    let url = try temp("s.txt", "a😀b\n")
    let (document, surface) = try open(url)
    for replacement in ["a😃b\n", "a🈀b\n"] {
      try Data(replacement.utf8).write(to: url)
      document.reconcileWithDisk()
      XCTAssertEqual(surface.text, replacement, "前提: 面は差し替わった")
      XCTAssertEqual(Array(document.text.utf16), Array(replacement.utf16), "写しの UTF-16 が面と同じ")
    }
  }

  func testDiskDigestMatchesSyncedRawBytesIncludingBOM() throws {
    let bom = Data([0xEF, 0xBB, 0xBF])
    let initial = bom + Data("hello\n".utf8)
    let url = try temp("digest.txt", "")
    try initial.write(to: url)
    let (document, surface) = try open(url)
    XCTAssertEqual(document.diskDigest, Data(SHA256.hash(data: initial)))

    surface.replace(NSRange(location: 0, length: 0), with: "x")
    XCTAssertEqual(
      document.diskDigest, Data(SHA256.hash(data: initial)), "未保存の編集では揃えたダイジェストは動かない")

    try document.save()
    let saved = bom + Data("xhello\n".utf8)
    XCTAssertEqual(document.diskDigest, Data(SHA256.hash(data: saved)))

    let external = Data("xhello\n".utf8)
    try external.write(to: url)
    document.reconcileWithDisk()
    XCTAssertEqual(
      document.diskDigest, Data(SHA256.hash(data: external)), "BOM が落ちた外部変更の受け入れも追従する")
  }
}
