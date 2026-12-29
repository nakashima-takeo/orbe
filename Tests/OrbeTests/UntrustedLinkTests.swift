import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class UntrustedLinkTests: OrbeTestCase {
  static let localHost = "orbe-test-host.local"

  var dir: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    dir = TestScratch.caseDir.appendingPathComponent("links", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  func testWebLinkWithHostOpensAsIs() {
    XCTAssertEqual(
      decision("https://example.com/a?b=1#c"),
      .allow(.url(URL(string: "https://example.com/a?b=1#c")!)))
    XCTAssertEqual(decision("http://example.com"), .allow(.url(URL(string: "http://example.com")!)))
  }

  func testWebLinkWithoutHostIsBlocked() {
    XCTAssertEqual(decision("https:relative/path"), .block(.invalidWeb))
  }

  func testMailtoOpensOnlyWithRecipient() {
    XCTAssertEqual(
      decision("mailto:a@example.com"), .allow(.url(URL(string: "mailto:a@example.com")!)))
    XCTAssertEqual(decision("mailto:"), .block(.malformed))
  }

  func testCustomSchemeRequiresConfirmation() {
    XCTAssertEqual(
      decision("vscode://file/etc/hosts"), .confirm(URL(string: "vscode://file/etc/hosts")!))
    XCTAssertEqual(decision("man:ls"), .confirm(URL(string: "man:ls")!))
  }

  func testLinkWithoutSchemeIsBlockedAsMalformed() {
    XCTAssertEqual(decision("/etc/hosts"), .block(.malformed))
    XCTAssertEqual(decision("example.com/a"), .block(.malformed))
    XCTAssertEqual(decision(""), .block(.malformed))
  }

  func testLinkWithInvisibleCharactersIsBlocked() {
    for scalar in Self.invisibleScalars {
      for raw in ["https://example.com/a\(scalar)b", "vscode://file/a\(scalar)b"] {
        XCTAssertEqual(
          decision(raw), .block(.unsafeCharacters), "U+\(Self.hex(scalar)) in \(raw.prefix(8))")
      }
    }
  }

  func testLinkWithVisibleNonASCIICharactersIsNotBlocked() {
    for raw in [
      "vscode://file/a b", "vscode://file/café", "vscode://file/日本語", "vscode://file/🦊",
    ] {
      XCTAssertEqual(decision(raw), .confirm(URL(string: raw)!), raw)
    }
    XCTAssertEqual(
      decision("https://例.jp/パス"),
      .allow(.url(URL(string: "https://xn--fsq.jp/%E3%83%91%E3%82%B9")!)))
  }

  func testFileLinkOnLocalHostIsAllowed() throws {
    let file = try makeFile("notes.txt")
    let path = file.path
    for raw in [
      "file://\(path)",
      "file://localhost\(path)",
      "file://\(Self.localHost)\(path)",
      "file://\(Self.localHost.uppercased())\(path)",
    ] {
      XCTAssertEqual(decision(raw), .allow(.text(canonical(file))), raw)
    }
  }

  func testFileLinkWithThisMachinesHostNameIsAllowedByDefault() throws {
    let file = try makeFile("notes.txt")
    var name = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
    XCTAssertEqual(gethostname(&name, name.count), 0)
    let raw = "file://\(String(cString: name))\(file.path)"
    XCTAssertEqual(UntrustedLink(raw).decision, .allow(.text(canonical(file))))
  }

  func testFileLinkWithQueryOrFragmentIsBlockedAsMalformed() throws {
    let file = try makeFile("notes.txt")
    XCTAssertEqual(decision("file://\(file.path)?x=1"), .block(.malformed))
    XCTAssertEqual(decision("file://\(file.path)?"), .block(.malformed))
    XCTAssertEqual(decision("file://\(file.path)#L1"), .block(.malformed))
    XCTAssertEqual(decision("file://\(file.path)#L1-L5"), .block(.malformed))
    XCTAssertEqual(decision("file://\(file.path)#"), .block(.malformed))
  }

  func testEditorLineFragmentAllowsValidTextLinesIncludingContentDetectedText() throws {
    let text = try makeFile("notes.txt")
    let spaced = try makeFile("my notes.txt")
    let japanese = try makeFile("設計書.md")
    let zig = try makeFile("main.zig", Data("const x = 1;\n".utf8))
    let script = try makeFile("tool", Data("#!/bin/sh\necho hi\n".utf8), executable: true)
    let ts = try makeFile("index.ts", Data("export const a = 1;\n".utf8))
    let link = dir.appendingPathComponent("alias.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: text)

    func editorDecision(_ raw: String) -> UntrustedLink.Decision {
      UntrustedLink(raw, localHosts: [Self.localHost], allowsFileLineFragment: true).decision
    }

    XCTAssertEqual(
      editorDecision("file://\(text.path)#L10"), .allow(.text(canonical(text), lines: .line(10))))
    XCTAssertEqual(
      editorDecision("file://\(text.path)#L10-L20"),
      .allow(.text(canonical(text), lines: .range(10...20))))
    XCTAssertEqual(
      editorDecision("file://\(text.path)#L10-L10"),
      .allow(.text(canonical(text), lines: .range(10...10))))
    XCTAssertEqual(
      editorDecision("file://\(link.path)#L3"), .allow(.text(canonical(text), lines: .line(3))))
    XCTAssertEqual(
      editorDecision("file://\(japanese.path)#L2-L4"),
      .allow(.text(canonical(japanese), lines: .range(2...4))))
    let encodedSpaced = spaced.path.replacingOccurrences(of: " ", with: "%20")
    XCTAssertEqual(
      editorDecision("file://\(encodedSpaced)#L7"),
      .allow(.text(canonical(spaced), lines: .line(7))))
    XCTAssertEqual(
      editorDecision("file://\(zig.path)#L2"), .allow(.text(canonical(zig), lines: .line(2))))
    XCTAssertEqual(
      editorDecision("file://\(script.path)#L1-L3"),
      .allow(.text(canonical(script), lines: .range(1...3))))
    XCTAssertEqual(
      editorDecision("file://\(ts.path)#L4"), .allow(.text(canonical(ts), lines: .line(4))))
  }

  func testEditorLineFragmentBlocksInvalidSyntaxNonTextAndPreservesPriority() throws {
    let text = try makeFile("notes.txt")

    func editorLink(_ raw: String) -> UntrustedLink {
      UntrustedLink(raw, localHosts: [Self.localHost], allowsFileLineFragment: true)
    }

    for suffix in [
      "#", "#section", "#L", "#L0", "#L01", "#L1-L02", "#L20-L10", "#l10", "#L1-2",
      "#L10-L20-L30", "#L%31", "#L99999999999999999999999", "?x=1", "?", "?x=1#L10", "?#L10",
    ] {
      XCTAssertEqual(
        editorLink("file://\(text.path)\(suffix)").decision, .block(.malformed), suffix)
    }

    let nonTexts = [
      try makeFile("pic.png", Self.binaryContent),
      try makeFile("clip.mp4", Self.binaryContent),
      try makeFile("bin.zig", Self.binaryContent),
      try makeDirectory("sub"),
      try makeFile("bundle.zip", Self.binaryContent),
      try makeFile("evil.code-workspace", Data("{}".utf8)),
      try makeDirectory("Fake.app"),
      try makeFile("ref.webloc"),
    ]
    for nonText in nonTexts {
      XCTAssertEqual(
        editorLink("file://\(nonText.path)#L10").decision, .block(.malformed),
        nonText.lastPathComponent)
    }

    XCTAssertEqual(
      editorLink("file://\(text.path)#L1\u{202E}").decision, .block(.unsafeCharacters))
    let remoteRaw = "file://other-host.local\(text.path)#L10"
    let remote = editorLink(remoteRaw)
    XCTAssertEqual(remote.decision, .block(.remoteFile))
    XCTAssertEqual(remote.displayString(for: remote.decision), remoteRaw)
    XCTAssertEqual(remote.copyString, canonical(text).path)

    let absentRaw = "file://\(dir.path)/absent.txt#L10"
    XCTAssertEqual(editorLink(absentRaw).decision, .block(.inaccessibleFile))

    let malformedRaw = "file://\(text.path)#L0"
    let malformed = editorLink(malformedRaw)
    XCTAssertEqual(malformed.displayString(for: malformed.decision), malformedRaw)
    XCTAssertEqual(malformed.copyString, canonical(text).path)
  }

  func testConfirmedFileLinkDisplaysResolvedPath() throws {
    let file = try makeFile("a.zip", Self.binaryContent)
    let link = dir.appendingPathComponent("alias.zip")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    let untrusted = UntrustedLink(
      "file://\(Self.localHost)\(link.path)", localHosts: [Self.localHost])
    let decision = untrusted.decision
    XCTAssertEqual(decision, .confirm(canonical(file)))
    XCTAssertEqual(untrusted.displayString(for: decision), canonical(file).path)
  }

  func testBlockedFileLinkDisplaysRawTextAndCopiesLocalPath() throws {
    let file = try makeFile("notes.txt")
    for raw in ["file://other-host.local\(file.path)", "file://\(file.path)?x=1"] {
      let untrusted = UntrustedLink(raw, localHosts: [Self.localHost])
      guard case .block = untrusted.decision else {
        XCTFail("\(raw) が開かないと判定されない: \(untrusted.decision)")
        continue
      }
      XCTAssertEqual(untrusted.displayString(for: untrusted.decision), raw)
      XCTAssertEqual(untrusted.copyString, canonical(file).path, raw)
    }
  }

  func testNonFileLinkDisplaysRawTextWithInvisibleCharactersVisualized() {
    let custom = UntrustedLink("vscode://file/a b/café/🦊")
    XCTAssertEqual(custom.displayString(for: custom.decision), "vscode://file/a b/café/🦊")
    for scalar in Self.invisibleScalars {
      let web = UntrustedLink("https://example.com/a\(scalar)b")
      let visualized = "https://example.com/a\\u{\(Self.hex(scalar))}b"
      XCTAssertEqual(web.displayString(for: web.decision), visualized)
      XCTAssertEqual(web.copyString, visualized)
    }
  }

  @MainActor
  func testBlockAlertCopyButtonWritesOnlyToIsolatedPasteboard() throws {
    let window = holdUntilTestEnds(OrbeWindowFake())
    AppPasteboard.current.clearContents()

    let copyText = "https://example.com/\\u{200B}spoof"
    UntrustedLinkAlert.block(
      .unsafeCharacters, display: copyText, copy: copyText, language: .ja, in: window)
    _ = try dismissAlertSheet(
      on: window, context: "OK で閉じる", returnCode: .alertFirstButtonReturn)
    XCTAssertNil(AppPasteboard.current.string(forType: .string), "OK ではコピーしない")

    UntrustedLinkAlert.block(
      .unsafeCharacters, display: copyText, copy: copyText, language: .ja, in: window)
    _ = try dismissAlertSheet(
      on: window, context: "コピーで閉じる", returnCode: .alertSecondButtonReturn)
    XCTAssertEqual(
      AppPasteboard.current.string(forType: .string), copyText,
      "コピーは隔離クリップボード AppPasteboard.current へ書き込む")
  }
}

extension UntrustedLinkTests {
  static let invisibleScalars: [Unicode.Scalar] = [
    "\u{00AD}", "\u{2061}", "\u{180E}", "\u{3164}", "\u{FE0F}", "\u{034F}", "\u{E0041}",
    "\u{200B}", "\u{202E}", "\u{2028}", "\u{00A0}", "\u{0A}", "\u{85}", "\u{E000}", "\u{FFFF}",
  ]

  static func hex(_ scalar: Unicode.Scalar) -> String {
    String(format: "%04X", scalar.value)
  }

  func decision(_ raw: String) -> UntrustedLink.Decision {
    UntrustedLink(raw, localHosts: [Self.localHost]).decision
  }

  static let textContent = Data("content\n".utf8)
  static let binaryContent = Data("\u{7F}ELF\u{0}\u{1}\u{0}".utf8)

  @discardableResult
  func makeFile(_ name: String, _ data: Data = textContent, executable: Bool = false) throws
    -> URL
  {
    let url = dir.appendingPathComponent(name)
    try data.write(to: url)
    try FileManager.default.setAttributes(
      [.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
    return url
  }

  func makeDirectory(_ name: String) throws -> URL {
    let url = dir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  func fileDecision(_ url: URL) -> UntrustedLink.Decision {
    decision("file://\(url.path)")
  }

  func canonical(_ url: URL) -> URL {
    let resolved = realpath(url.path, nil)!
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved))
  }
}
