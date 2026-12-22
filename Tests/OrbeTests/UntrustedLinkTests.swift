import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// OSC 8 リンク（端末出力が見えている文字列と別の対象を指せるリンク）を開く前の判定を固定する。
/// 判定は allow（Orbe が決めた開き先つき）/ confirm / block の 3 値。ローカルファイルの家族ごとの開き先は
/// `UntrustedLinkTests+Files.swift` が持ち、ファイル系は caseDir に置いた実ファイルで判定させる。
///
/// 壊れると何が起きるか: 端末出力が仕込んだアプリ・実行形式・転送ファイル・別ホストのファイル・不可視文字で
/// 偽装した URL が、⌘クリック 1 回で開かれる。実行ビット付きのスクリプトが Terminal などの実行系アプリに
/// 渡って実行される。逆に判定が厳しすぎると、`ls --hyperlink`・ripgrep が出す `file://<このMacのホスト名>/path` や
/// web リンクが開かなくなり、日常のファイルリンクが使えなくなる。`vscode://` 等が確認無しに開けば、任意の登録アプリが
/// 端末出力の意のままに起動する。
final class UntrustedLinkTests: OrbeTestCase {
  static let localHost = "orbe-test-host.local"

  var dir: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    dir = TestScratch.caseDir.appendingPathComponent("links", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  // MARK: - web と mailto

  /// host のある http / https は、元の URL のまま URL の既定アプリで開く。
  func testWebLinkWithHostOpensAsIs() {
    XCTAssertEqual(
      decision("https://example.com/a?b=1#c"),
      .allow(.url(URL(string: "https://example.com/a?b=1#c")!)))
    XCTAssertEqual(decision("http://example.com"), .allow(.url(URL(string: "http://example.com")!)))
  }

  /// authority の無い web URL は、消費者ごとに解決が変わるので開かない。
  func testWebLinkWithoutHostIsBlocked() {
    XCTAssertEqual(decision("https:relative/path"), .block(.invalidWeb))
  }

  /// 宛先のある mailto は開き、宛先の無い mailto は開かない。
  func testMailtoOpensOnlyWithRecipient() {
    XCTAssertEqual(
      decision("mailto:a@example.com"), .allow(.url(URL(string: "mailto:a@example.com")!)))
    XCTAssertEqual(decision("mailto:"), .block(.malformed))
  }

  // MARK: - 独自 scheme

  /// web・mailto・file 以外の scheme は、開く前に人の確認を求める。
  func testCustomSchemeRequiresConfirmation() {
    XCTAssertEqual(
      decision("vscode://file/etc/hosts"), .confirm(URL(string: "vscode://file/etc/hosts")!))
    XCTAssertEqual(decision("man:ls"), .confirm(URL(string: "man:ls")!))
  }

  // MARK: - 不正形式と不可視文字

  /// scheme の無い文字列（相対参照・素のパス・空）は開かない。
  func testLinkWithoutSchemeIsBlockedAsMalformed() {
    XCTAssertEqual(decision("/etc/hosts"), .block(.malformed))
    XCTAssertEqual(decision("example.com/a"), .block(.malformed))
    XCTAssertEqual(decision(""), .block(.malformed))
  }

  /// 表示と実体を食い違わせうる文字（制御・書式・区切り・既定で無視される文字）を含む URL は、
  /// scheme が web でも独自でも開かない。
  func testLinkWithInvisibleCharactersIsBlocked() {
    for scalar in Self.invisibleScalars {
      for raw in ["https://example.com/a\(scalar)b", "vscode://file/a\(scalar)b"] {
        XCTAssertEqual(
          decision(raw), .block(.unsafeCharacters), "U+\(Self.hex(scalar)) in \(raw.prefix(8))")
      }
    }
  }

  /// 通常の空白・アクセント付き文字・日本語・絵文字は不可視文字として扱わない。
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

  // MARK: - file の host

  /// host が空・localhost・このマシンの名前（大文字小文字を問わない）のファイルリンクは開く。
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

  /// このマシンが実際に名乗るホスト名のファイルリンク（`ls --hyperlink` の出力形）は、既定の判定で開く。
  func testFileLinkWithThisMachinesHostNameIsAllowedByDefault() throws {
    let file = try makeFile("notes.txt")
    var name = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
    XCTAssertEqual(gethostname(&name, name.count), 0)
    let raw = "file://\(String(cString: name))\(file.path)"
    XCTAssertEqual(UntrustedLink(raw).decision, .allow(.text(canonical(file))))
  }

  /// このマシン以外の host を指すファイルリンクは、同じパスのファイルがあっても開かない。
  func testFileLinkOnOtherHostIsBlocked() throws {
    let file = try makeFile("notes.txt")
    XCTAssertEqual(decision("file://other-host.local\(file.path)"), .block(.remoteFile))
  }

  /// query や fragment の付いたファイルリンクは、既定では開かない。
  func testFileLinkWithQueryOrFragmentIsBlockedAsMalformed() throws {
    let file = try makeFile("notes.txt")
    XCTAssertEqual(decision("file://\(file.path)?x=1"), .block(.malformed))
    XCTAssertEqual(decision("file://\(file.path)?"), .block(.malformed))
    XCTAssertEqual(decision("file://\(file.path)#L1"), .block(.malformed))
    XCTAssertEqual(decision("file://\(file.path)#L1-L5"), .block(.malformed))
    XCTAssertEqual(decision("file://\(file.path)#"), .block(.malformed))
  }

  /// `allowsFileLineFragment: true`（エディター面規則）では、型テキストおよび中身判定テキスト
  /// （`.zig`・実行ビット付き無拡張子スクリプト・`.ts`）に限り `#L<行>`・`#L<開始>-L<終了>` を受理する。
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

  /// `allowsFileLineFragment: true` でも、不正なフラグメント・クエリ・オーバーフロー・非テキストへの `#L` は
  /// `.malformed` でブロックし、不可視文字・別ホスト・不在の優先順位と表示／コピー文字列を保つ。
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

  // MARK: - 表示文字列

  /// 確認に回るファイルリンクの表示は、端末出力の綴りではなく開く実体のパス。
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

  /// 開かなかったファイルリンクの表示は、理由（別ホスト・query 等）が見える元の文字列。コピーは
  /// ホスト名が変わった直後の逃げ道として、このマシンで開けるローカルのパス。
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

  /// ファイル以外のリンクは表示もコピーも元の文字列で、不可視文字は `\u{XXXX}` として見せる。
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

  // MARK: - OSC 8 由来の識別

  /// libghostty が OSC 8 由来と伝えるリンクは、画面の文字列から見つけたリンクと区別される（区別が消えると、OSC 8 の scheme の
  /// 無い文字列がローカルのパスとして読まれ、見えている文字列と別の HTML がブラウザで開く）。
  func testOSC8KindIsDistinguishedFromDetectedLinks() {
    XCTAssertEqual(OpenURL.Kind(GHOSTTY_ACTION_OPEN_URL_KIND_OSC8), .osc8)
    XCTAssertNotEqual(OpenURL.Kind(GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN), .osc8)
  }
}

// MARK: - Helpers

extension UntrustedLinkTests {
  /// ソフトハイフン・不可視の関数適用・モンゴル語母音区切り・ハングルの埋め字・異体字セレクタ・
  /// 結合書記素接合子・タグ文字・ゼロ幅空白・方向上書き・行区切り・ノーブレークスペース・C0/C1 制御・
  /// 私用領域・非文字（未割当）。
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
  /// UTF-8 としては正しいが NUL を含む（テキストと見なされない）中身。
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

  /// `..` と symlink を畳んだ実体（`/private` を剥がす Foundation の解決ではなく realpath(3) と同じ）。
  func canonical(_ url: URL) -> URL {
    let resolved = realpath(url.path, nil)!
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved))
  }
}
