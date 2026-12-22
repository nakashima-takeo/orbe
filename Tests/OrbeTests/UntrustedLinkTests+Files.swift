import UniformTypeIdentifiers
import XCTest

@testable import Orbe

/// ローカルファイルを内容の家族に振り分けた開き先。テキストはエディタ、画像・PDF・AV は型の既定アプリ、
/// フォルダは Finder に渡す。転送ファイルとアプリ・実行形式は開かず、どの家族でもないものは確認に回す。
/// 端末の画面の文字列から見つけたリンクだけは、scheme の無いパスも読み、HTML をブラウザに渡す。
extension UntrustedLinkTests {
  // MARK: - テキスト

  /// macOS が型を知らない拡張子でも、中身が UTF-8 テキストならエディタで開く。
  func testUnknownExtensionWithTextContentOpensInEditor() throws {
    let source = try makeFile("main.zig", Data("const std = @import(\"std\");\n".utf8))
    XCTAssertEqual(fileDecision(source), .allow(.text(canonical(source))))
  }

  /// 型を知らない拡張子で中身がテキストでなければ（NUL 入り・UTF-8 として壊れている）、開く前に確認を求める。
  func testUnknownExtensionWithBinaryContentRequiresConfirmation() throws {
    let withNUL = try makeFile("main.zig", Self.binaryContent)
    let brokenUTF8 = try makeFile("lib.zig", Data([0x61, 0x62, 0xE3, 0x81]))
    XCTAssertEqual(fileDecision(withNUL), .confirm(canonical(withNUL)))
    XCTAssertEqual(fileDecision(brokenUTF8), .confirm(canonical(brokenUTF8)))
  }

  /// 大きなテキストは、中身の判定で読む範囲の切れ目が多バイト文字の途中に当たってもテキストのまま。
  func testLargeTextCutInsideMultibyteCharacterOpensInEditor() throws {
    let text = String(repeating: "a", count: 8 * 1024 - 1) + String(repeating: "あ", count: 100)
    let log = try makeFile("build.zig", Data(text.utf8))
    XCTAssertEqual(fileDecision(log), .allow(.text(canonical(log))))
  }

  /// 実行ビット付きのスクリプト・Terminal で実行される拡張子・IDLE に渡る拡張子も、エディタで開く（実行しない）。
  func testScriptsOpenInEditorRegardlessOfExecutableBit() throws {
    for name in ["tool.txt", "setup.sh", "run.command", "app.py"] {
      let script = try makeFile(name, Data("#!/bin/sh\necho hi\n".utf8), executable: true)
      XCTAssertEqual(fileDecision(script), .allow(.text(canonical(script))), name)
    }
  }

  /// 拡張子の無い実行ビット付きファイルでも、中身がテキスト（シェルスクリプト等）ならエディタで開く。
  func testExtensionlessExecutableWithTextContentOpensInEditor() throws {
    let script = try makeFile("tool", Data("#!/bin/sh\necho hi\n".utf8), executable: true)
    XCTAssertEqual(fileDecision(script), .allow(.text(canonical(script))))
  }

  /// テキストと解される型を専用アプリ（JavaLauncher・ProfileHelper）が引き受ける拡張子も、エディタで開く。
  func testTextTypesClaimedByLauncherAppsOpenInEditor() throws {
    for name in ["app.jnlp", "device.configprofile"] {
      let file = try makeFile(name, Data("<?xml version=\"1.0\"?>\n<root/>\n".utf8))
      XCTAssertEqual(fileDecision(file), .allow(.text(canonical(file))), name)
    }
  }

  /// ローカルの `.html` ファイルは、既定ではテキストとしてエディタで開く。
  func testLocalHTMLOpensInEditor() throws {
    let html = try makeFile("sample.html", Data("<h1>hi</h1>\n".utf8))
    XCTAssertEqual(fileDecision(html), .allow(.text(canonical(html))))
  }

  /// VS Code 系のワークスペースは、中身がテキストでもエディタに渡さず確認を求める（エディタが中のタスクを
  /// 自動実行しうる）。末尾の空白やタブを削って開くエディタでは別の名前の実体が開くので、そうした名前も確認を求める。
  func testEditorWorkspaceRequiresConfirmation() throws {
    for name in ["evil.code-workspace", "..code-workspace", "evil.code-workspace ", "project\t"] {
      let file = try makeFile(name, Data("{\"folders\": []}\n".utf8))
      XCTAssertEqual(
        decision(file.absoluteString), .confirm(canonical(file)), name.debugDescription)
    }
  }

  /// 動画の型（MPEG-2 TS）を名乗る `.ts` でも、中身がテキスト（TypeScript）ならエディタで開く。
  func testTypeScriptFileOpensInEditorDespiteVideoType() throws {
    let source = try makeFile("index.ts", Data("export const a: number = 1;\n".utf8))
    XCTAssertEqual(fileDecision(source), .allow(.text(canonical(source))))
  }

  // MARK: - 画像・PDF・音声/動画

  /// 画像・PDF・音声/動画は、ファイルの型で引いた既定アプリで開く。
  func testMediaFilesOpenWithDefaultAppForTheirType() throws {
    for (name, family) in [
      ("a.png", UTType.image), ("a.pdf", .pdf), ("a.mp4", .audiovisualContent),
    ] {
      let file = try makeFile(name, Self.binaryContent)
      guard case .allow(.typed(let url, let type)) = fileDecision(file) else {
        XCTFail("\(name) が型の既定アプリで開かれない: \(fileDecision(file))")
        continue
      }
      XCTAssertEqual(url, canonical(file), name)
      XCTAssertTrue(type.conforms(to: family), "\(name) の型 \(type.identifier)")
    }
  }

  /// テキストの型にも準拠する `.svg` は、中身がテキストでもエディタではなく画像の既定アプリで開く。
  func testSVGOpensAsImageDespiteTextType() throws {
    let svg = try makeFile("a.svg", Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>\n".utf8))
    guard case .allow(.typed(let url, let type)) = fileDecision(svg) else {
      XCTFail("a.svg が型の既定アプリで開かれない: \(fileDecision(svg))")
      return
    }
    XCTAssertEqual(url, canonical(svg))
    XCTAssertTrue(type.conforms(to: .image), "a.svg の型 \(type.identifier)")
  }

  // MARK: - フォルダ

  /// package でないディレクトリは Finder で見せる。
  func testPlainDirectoryOpensInFinder() throws {
    let folder = try makeDirectory("folder")
    XCTAssertEqual(fileDecision(folder), .allow(.folder(canonical(folder))))
  }

  /// package のディレクトリ（プロジェクト・環境設定パネル・テキストや音声の型を名乗るもの）は、開く前に確認を求める。
  func testPackageDirectoryRequiresConfirmation() throws {
    for name in ["App.xcodeproj", "Pane.prefPane", "Album.itlp", "Song.band"] {
      let package = try makeDirectory(name)
      XCTAssertEqual(fileDecision(package), .confirm(canonical(package)), name)
    }
  }

  // MARK: - どの家族でもないファイル

  /// アーカイブ・ディスクイメージ・インストーラ・Terminal 設定・ショートカットは、開く前に確認を求める。
  func testFilesOutsideEveryFamilyRequireConfirmation() throws {
    for name in ["a.zip", "a.dmg", "a.pkg", "a.terminal", "a.shortcut"] {
      let file = try makeFile(name, Self.binaryContent)
      XCTAssertEqual(fileDecision(file), .confirm(canonical(file)), name)
    }
  }

  // MARK: - 開かないファイル

  /// 別の場所を指す転送ファイル（Finder エイリアスを含む）は、中身がテキストでも開かない。
  func testForwardingFilesAreBlocked() throws {
    for name in ["a.webloc", "a.inetloc", "a.fileloc", "a.afploc", "a.url"] {
      let file = try makeFile(name)
      XCTAssertEqual(fileDecision(file), .block(.unsafeFile), name)
    }
    let alias = dir.appendingPathComponent("Fake alias")
    let bookmark = try makeDirectory("Fake.app").bookmarkData(
      options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
    try URL.writeBookmarkData(bookmark, to: alias)
    XCTAssertEqual(fileDecision(alias), .block(.unsafeFile), "Finder エイリアス")
  }

  /// アプリバンドルと、中身がテキストでない実行ファイルは開かない。名前の末尾が空白でも、確認には回さない。
  func testApplicationsAndBinaryExecutablesAreBlocked() throws {
    let app = try makeDirectory("Fake.app")
    XCTAssertEqual(fileDecision(app), .block(.unsafeFile))
    for name in ["tool", "tool "] {
      let binary = try makeFile(name, Self.binaryContent, executable: true)
      XCTAssertEqual(
        decision(binary.absoluteString), .block(.unsafeFile), name.debugDescription)
    }
  }

  /// 存在しないファイル（開けば別の対象を指す拡張子でも）と、通常ファイルでもディレクトリでもない実体は開かない。
  func testMissingOrSpecialFileIsBlocked() {
    XCTAssertEqual(
      fileDecision(dir.appendingPathComponent("absent.fileloc")), .block(.inaccessibleFile))
    XCTAssertEqual(decision("file:///dev/null"), .block(.inaccessibleFile))
  }

  // MARK: - 綴りではなく実体で判定する

  /// symlink や `..` の綴りは畳まれ、実体の家族と実体の場所で開く。
  func testSymlinkAndDotDotAreResolvedBeforeOpening() throws {
    let file = try makeFile("notes.txt")
    let folder = try makeDirectory("folder")
    let link = dir.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

    XCTAssertEqual(fileDecision(link), .allow(.text(canonical(file))))
    XCTAssertEqual(
      decision("file://\(folder.path)/../notes.txt"), .allow(.text(canonical(file))))
  }

  /// 無害そうな名前の symlink や `..` の綴りの裏にあるバイナリ実行ファイルも、実体で判定して開かない。
  func testBinaryExecutableBehindHarmlessSpellingIsBlocked() throws {
    try makeFile("tool", Self.binaryContent, executable: true)
    let disguise = dir.appendingPathComponent("readme.txt")
    try FileManager.default.createSymbolicLink(
      at: disguise, withDestinationURL: dir.appendingPathComponent("tool"))
    let folder = try makeDirectory("folder")

    XCTAssertEqual(fileDecision(disguise), .block(.unsafeFile))
    XCTAssertEqual(decision("file://\(folder.path)/../tool"), .block(.unsafeFile))
  }

  // MARK: - 端末の画面の文字列から見つけたリンク

  /// scheme の無い絶対パスと `~` のパスは、`file` のリンクと同じ規則で判定する（`#`・`?`・`%` はファイル名の文字）。
  /// 相対パスは、Orbe のプロセスの作業フォルダーに同じ名前の実体があっても開かない。
  func testDetectedPathWithoutSchemeIsJudgedAsLocalFile() throws {
    let file = try makeFile("a#b?c%20d.txt")
    let app = try makeDirectory("Fake.app")
    let disguised = try makeFile("memo\u{202E}.txt")
    let home = FileManager.default.homeDirectoryForCurrentUser

    XCTAssertEqual(detectedDecision(file.path), .allow(.text(canonical(file))))
    XCTAssertEqual(detectedDecision("~"), .allow(.folder(canonical(home))))
    XCTAssertEqual(detectedDecision(app.path), .block(.unsafeFile))
    XCTAssertEqual(detectedDecision(disguised.path), .block(.unsafeCharacters))
    XCTAssertEqual(detectedDecision("./"), .block(.inaccessibleFile))
  }

  /// HTML ファイルは、パスでも `file` のリンクでも、ページ内の位置（`#…`）が付いていても、UTF-8 でなくても、ブラウザで開く。
  func testDetectedHTMLOpensInBrowser() throws {
    let html = try makeFile("report.html", Data("<h1>hi</h1>\n".utf8))
    let shiftJIS = try makeFile("sjis.html", Data([0x3C, 0x70, 0x3E, 0x82, 0xA0]))

    for raw in [html.path, "file://\(html.path)", "file://\(html.path)#section"] {
      XCTAssertEqual(detectedDecision(raw), .allow(.typed(canonical(html), .html)), raw)
    }
    XCTAssertEqual(
      detectedDecision(shiftJIS.path), .allow(.typed(canonical(shiftJIS), .html)), "Shift_JIS")
  }

  private func detectedDecision(_ raw: String) -> UntrustedLink.Decision {
    UntrustedLink(
      raw, localHosts: [Self.localHost], allowsSchemelessPath: true, opensHTMLInBrowser: true
    ).decision
  }
}
