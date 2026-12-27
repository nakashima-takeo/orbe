import UniformTypeIdentifiers
import XCTest

@testable import Orbe

extension UntrustedLinkTests {

  func testUnknownExtensionWithBinaryContentRequiresConfirmation() throws {
    let withNUL = try makeFile("main.zig", Self.binaryContent)
    let brokenUTF8 = try makeFile("lib.zig", Data([0x61, 0x62, 0xE3, 0x81]))
    XCTAssertEqual(fileDecision(withNUL), .confirm(canonical(withNUL)))
    XCTAssertEqual(fileDecision(brokenUTF8), .confirm(canonical(brokenUTF8)))
  }

  func testLargeTextCutInsideMultibyteCharacterOpensInEditor() throws {
    let text = String(repeating: "a", count: 8 * 1024 - 1) + String(repeating: "あ", count: 100)
    let log = try makeFile("build.zig", Data(text.utf8))
    XCTAssertEqual(fileDecision(log), .allow(.text(canonical(log))))
  }

  func testScriptsOpenInEditorRegardlessOfExecutableBit() throws {
    for name in ["tool.txt", "setup.sh", "run.command", "app.py"] {
      let script = try makeFile(name, Data("#!/bin/sh\necho hi\n".utf8), executable: true)
      XCTAssertEqual(fileDecision(script), .allow(.text(canonical(script))), name)
    }
  }

  func testTextTypesClaimedByLauncherAppsOpenInEditor() throws {
    for name in ["app.jnlp", "device.configprofile"] {
      let file = try makeFile(name, Data("<?xml version=\"1.0\"?>\n<root/>\n".utf8))
      XCTAssertEqual(fileDecision(file), .allow(.text(canonical(file))), name)
    }
  }

  func testLocalHTMLOpensInEditor() throws {
    let html = try makeFile("sample.html", Data("<h1>hi</h1>\n".utf8))
    XCTAssertEqual(fileDecision(html), .allow(.text(canonical(html))))
  }

  func testEditorWorkspaceRequiresConfirmation() throws {
    for name in ["evil.code-workspace", "..code-workspace", "evil.code-workspace ", "project\t"] {
      let file = try makeFile(name, Data("{\"folders\": []}\n".utf8))
      XCTAssertEqual(
        decision(file.absoluteString), .confirm(canonical(file)), name.debugDescription)
    }
  }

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

  func testSVGOpensAsImageDespiteTextType() throws {
    let svg = try makeFile("a.svg", Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>\n".utf8))
    guard case .allow(.typed(let url, let type)) = fileDecision(svg) else {
      XCTFail("a.svg が型の既定アプリで開かれない: \(fileDecision(svg))")
      return
    }
    XCTAssertEqual(url, canonical(svg))
    XCTAssertTrue(type.conforms(to: .image), "a.svg の型 \(type.identifier)")
  }

  func testPlainDirectoryOpensInFinder() throws {
    let folder = try makeDirectory("folder")
    XCTAssertEqual(fileDecision(folder), .allow(.folder(canonical(folder))))
  }

  func testPackageDirectoryRequiresConfirmation() throws {
    for name in ["App.xcodeproj", "Pane.prefPane", "Album.itlp", "Song.band"] {
      let package = try makeDirectory(name)
      XCTAssertEqual(fileDecision(package), .confirm(canonical(package)), name)
    }
  }

  func testFilesOutsideEveryFamilyRequireConfirmation() throws {
    for name in ["a.zip", "a.dmg", "a.pkg", "a.terminal", "a.shortcut"] {
      let file = try makeFile(name, Self.binaryContent)
      XCTAssertEqual(fileDecision(file), .confirm(canonical(file)), name)
    }
  }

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

  func testApplicationsAndBinaryExecutablesAreBlocked() throws {
    let app = try makeDirectory("Fake.app")
    XCTAssertEqual(fileDecision(app), .block(.unsafeFile))
    for name in ["tool", "tool "] {
      let binary = try makeFile(name, Self.binaryContent, executable: true)
      XCTAssertEqual(
        decision(binary.absoluteString), .block(.unsafeFile), name.debugDescription)
    }
  }

  func testMissingOrSpecialFileIsBlocked() {
    XCTAssertEqual(
      fileDecision(dir.appendingPathComponent("absent.fileloc")), .block(.inaccessibleFile))
    XCTAssertEqual(decision("file:///dev/null"), .block(.inaccessibleFile))
  }

  func testSymlinkAndDotDotAreResolvedBeforeOpening() throws {
    let file = try makeFile("notes.txt")
    let folder = try makeDirectory("folder")
    let link = dir.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

    XCTAssertEqual(fileDecision(link), .allow(.text(canonical(file))))
    XCTAssertEqual(
      decision("file://\(folder.path)/../notes.txt"), .allow(.text(canonical(file))))
  }

  func testBinaryExecutableBehindHarmlessSpellingIsBlocked() throws {
    try makeFile("tool", Self.binaryContent, executable: true)
    let disguise = dir.appendingPathComponent("readme.txt")
    try FileManager.default.createSymbolicLink(
      at: disguise, withDestinationURL: dir.appendingPathComponent("tool"))
    let folder = try makeDirectory("folder")

    XCTAssertEqual(fileDecision(disguise), .block(.unsafeFile))
    XCTAssertEqual(decision("file://\(folder.path)/../tool"), .block(.unsafeFile))
  }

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

  func testDetectedHTMLOpensInBrowser() throws {
    let html = try makeFile("report.html", Data("<h1>hi</h1>\n".utf8))
    let shiftJIS = try makeFile("sjis.html", Data([0x3C, 0x70, 0x3E, 0x82, 0xA0]))

    for raw in [html.path, "file://\(html.path)", "file://\(html.path)#section"] {
      XCTAssertEqual(detectedDecision(raw), .allow(.typed(canonical(html), .html)), raw)
    }
    XCTAssertEqual(
      detectedDecision(shiftJIS.path), .allow(.typed(canonical(shiftJIS), .html)), "Shift_JIS")
  }

  func testFileURLWithFullwidthBracketsAndPercentEscapesResolvesCleanly() throws {
    let nestedDir = try makeDirectory("dir（1）")
    let nestedFile = nestedDir.appendingPathComponent("notes.txt")
    try Self.textContent.write(to: nestedFile)
    let percentFile = try makeFile("hosts（1）.bak")
    let lineFile = try makeFile("hosts（旧）.txt")
    let pdfFile = try makeFile("資料（確定）.pdf", Self.binaryContent)

    func editorLink(_ raw: String) -> UntrustedLink {
      UntrustedLink(raw, localHosts: [Self.localHost], allowsFileLineFragment: true)
    }

    XCTAssertEqual(
      editorLink("file://\(nestedFile.path)").decision, .allow(.text(canonical(nestedFile))))

    let encodedDotRaw = "file://\(dir.path)/hosts（1）%2Ebak"
    let encodedDotLink = editorLink(encodedDotRaw)
    XCTAssertEqual(encodedDotLink.decision, .allow(.text(canonical(percentFile))))
    XCTAssertEqual(encodedDotLink.copyString, canonical(percentFile).path)
    XCTAssertEqual(
      editorLink("\(encodedDotRaw)#L12").decision,
      .allow(.text(canonical(percentFile), lines: .line(12))))

    XCTAssertEqual(
      editorLink("file://\(lineFile.path)#L12").decision,
      .allow(.text(canonical(lineFile), lines: .line(12))))

    guard
      case .allow(.typed(let resolvedPDF, let type)) = editorLink("file://\(pdfFile.path)").decision
    else {
      XCTFail("全角括弧を含む PDF が型判定されない")
      return
    }
    XCTAssertEqual(resolvedPDF, canonical(pdfFile))
    XCTAssertTrue(type.conforms(to: .pdf))

    let parsedDot = try XCTUnwrap(UntrustedLink.parseURL("file:///etc/hosts（1）%2Ebak#L12"))
    XCTAssertEqual(parsedDot.absoluteString, "file:///etc/hosts%EF%BC%881%EF%BC%89%2Ebak#L12")
    XCTAssertEqual(parsedDot.path(percentEncoded: false), "/etc/hosts（1）.bak")
    XCTAssertEqual(parsedDot.fragment(percentEncoded: true), "L12")

    let parsedMalformedPercent = try XCTUnwrap(UntrustedLink.parseURL("file:///etc/hosts（1）%ZZbak"))
    XCTAssertEqual(parsedMalformedPercent.path(percentEncoded: false), "/etc/hosts（1）%ZZbak")

    XCTAssertEqual(
      UntrustedLink("https://例.jp/パス%20a", localHosts: []).webURL?.absoluteString,
      "https://xn--fsq.jp/%E3%83%91%E3%82%B9%20a")
  }

  func testFileURLPercentEncodedSlashAndHashDoNotAliasExistingFiles() throws {
    let docsDir = try makeDirectory("資料")
    let nestedNotes = docsDir.appendingPathComponent("notes.txt")
    try Self.textContent.write(to: nestedNotes)
    let docFile = try makeFile("資料.txt")
    let swiftFile = try makeFile("a.swift")

    func editorDecision(_ raw: String) -> UntrustedLink.Decision {
      UntrustedLink(raw, localHosts: [Self.localHost], allowsFileLineFragment: true).decision
    }

    XCTAssertEqual(
      editorDecision("file://\(dir.path)/資料%2Fnotes.txt"), .block(.inaccessibleFile))
    XCTAssertEqual(
      editorDecision("file://\(nestedNotes.path)"), .allow(.text(canonical(nestedNotes))))
    XCTAssertEqual(
      editorDecision("file://\(dir.path)/資料.txt%23L12"), .block(.inaccessibleFile))
    XCTAssertEqual(
      editorDecision("file://\(dir.path)/資料.txt%3A12"), .block(.inaccessibleFile))
    XCTAssertEqual(
      editorDecision("file://\(docFile.path)#L12"),
      .allow(.text(canonical(docFile), lines: .line(12))))
    XCTAssertEqual(
      editorDecision("file://\(swiftFile.path)#L12"),
      .allow(.text(canonical(swiftFile), lines: .line(12))))
    XCTAssertEqual(
      editorDecision("file://\(swiftFile.path)#L12（定義）"), .block(.malformed))
  }

  func testFileURLBlocksPercentEncodedNULAndUnsafeCharactersWithoutAliasing() throws {
    let nulNamed = try makeFile("設計 a%00.txt")
    let bidiNamed = try makeFile("a\u{202E}b.txt")
    let tabNamed = try makeFile("（A、B）\tx.txt")

    func editorLink(_ raw: String) -> UntrustedLink {
      UntrustedLink(raw, localHosts: [Self.localHost], allowsFileLineFragment: true)
    }

    let nulRaw = "file://\(dir.path)/設計%20a%00.txt"
    let nulLink = editorLink(nulRaw)
    XCTAssertEqual(nulLink.decision, .block(.unsafeCharacters))
    XCTAssertEqual(nulLink.copyString, nulRaw)

    let escapedPercentRaw = "file://\(dir.path)/設計%20a%2500.txt"
    let escapedPercentLink = editorLink(escapedPercentRaw)
    XCTAssertEqual(escapedPercentLink.decision, .allow(.text(canonical(nulNamed))))
    XCTAssertEqual(escapedPercentLink.copyString, canonical(nulNamed).path)

    let bidiRaw = "file://\(dir.path)/a%E2%80%AEb.txt"
    let bidiLink = editorLink(bidiRaw)
    XCTAssertEqual(bidiLink.decision, .block(.unsafeCharacters))
    XCTAssertEqual(bidiLink.copyString, bidiRaw)
    XCTAssertTrue(FileManager.default.fileExists(atPath: bidiNamed.path))

    let tabRaw = "file://\(dir.path)/（A、B）%09x.txt"
    let tabLink = editorLink(tabRaw)
    XCTAssertEqual(tabLink.decision, .block(.unsafeCharacters))
    XCTAssertEqual(tabLink.copyString, tabRaw)
    XCTAssertTrue(FileManager.default.fileExists(atPath: tabNamed.path))

    let malformedRaw = "file://\(dir.path)/a%FFb.txt"
    let malformedLink = editorLink(malformedRaw)
    XCTAssertEqual(malformedLink.decision, .block(.malformed))
    XCTAssertEqual(malformedLink.copyString, malformedRaw)
  }

  private func detectedDecision(_ raw: String) -> UntrustedLink.Decision {
    UntrustedLink(
      raw, localHosts: [Self.localHost], allowsSchemelessPath: true, opensHTMLInBrowser: true
    ).decision
  }
}
