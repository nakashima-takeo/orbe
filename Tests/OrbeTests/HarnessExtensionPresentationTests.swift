import Foundation
import XCTest

@testable import Orbe

final class HarnessExtensionPresentationTests: OrbeTestCase {
  func testCommandLineQuotesEmptyArgsBackslashesCombiningQuotesAndHead() {
    XCTAssertEqual(
      HarnessExtensionPreviewBuilder.commandLine(.bareCommand("tool"), args: ["", "plain"]),
      "tool \"\" plain",
      "空引数は空の二重引用符として保持する")

    XCTAssertEqual(
      HarnessExtensionPreviewBuilder.commandLine(
        .bareCommand("tool"), args: ["a\"\u{0301}b", "a\"\u{FE0F}b", "a\u{0600}\"b"]),
      "tool \"a\\\"\u{0301}b\" \"a\\\"\u{FE0F}b\" \"a\u{0600}\\\"b\"",
      "結合文字隣接の引用符も引用・エスケープする")

    XCTAssertEqual(
      HarnessExtensionPreviewBuilder.commandLine(.bareCommand("tool"), args: ["a\u{0600} b"]),
      "tool \"a\u{0600} b\"",
      "Prepend 結合文字に隣接する空白も引用する")

    XCTAssertEqual(
      HarnessExtensionPreviewBuilder.commandLine(
        .bareCommand("tool"), args: [#"a\b c"#, #"x\"y"#, #"end \"#]),
      #"tool "a\\b c" "x\\\"y" "end \\""#,
      "バックスラッシュと引用符の両方をエスケープし末尾バックスラッシュで引用が壊れない")

    XCTAssertEqual(
      HarnessExtensionPreviewBuilder.commandLine(
        .absolutePath("/opt/my tool/bin"), args: ["arg"]),
      "\"/opt/my tool/bin\" arg",
      "空白を含む絶対パスコマンド先頭語も引用する")

    XCTAssertEqual(
      HarnessExtensionPreviewBuilder.commandLine(
        .packageRelative(resolvedPath: "/root/bin/run", raw: "${PLUGIN_ROOT}/a\"\u{0301} b/run"),
        args: [""]),
      "\"${PLUGIN_ROOT}/a\\\"\u{0301} b/run\" \"\"",
      "結合文字付き引用符や空白を含むパッケージ相対コマンド先頭語も引用する")

    var builder = HarnessExtensionPreviewBuilder()
    let server = HarnessExtensionMCPServer(
      name: "srv",
      source: .repository,
      plugin: nil,
      pluginRootPath: "/root",
      transport: .stdio(
        command: .absolutePath("/opt/my tool/bin"),
        args: ["", "a\"\u{0301}b", #"end \"#],
        env: []),
      validity: .valid,
      diagnostics: [])
    let item = builder.mcpServer(server, isConflicted: false)
    XCTAssertEqual(
      item.target?.text,
      "\"/opt/my tool/bin\" \"\" \"a\\\"\u{0301}b\" \"end \\\\\"",
      "MCP プレビュー生成でも同じ引用規則が適用される")
  }
}
