import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessAdapterValidationTests: OrbeTestCase {
  func testUTF8ByteBoundaryRejectsGraphemeBypassAndAcceptsCombiningNames() throws {
    let rejectedPaths = [
      "../\u{0301}pwn",
      "/\u{0301}etc/passwd",
      "dir//\u{0301}file",
      "../\u{200D}pwn",
      "a\u{0600}/../pwn",
      "../\u{0301}\u{0600}/..",
    ]
    for raw in rejectedPaths {
      XCTAssertThrowsError(try HarnessAdapterPathValidator.normalizeRelativePath(raw), raw) { err in
        guard case .invalidRelativePath = err as? HarnessAdapterError else {
          return XCTFail("expected invalidRelativePath for \(raw), got \(err)")
        }
      }
    }

    XCTAssertEqual(
      try HarnessAdapterPathValidator.normalizeRelativePath("\u{0301}child"), ["\u{0301}child"])
    XCTAssertEqual(
      try HarnessAdapterPathValidator.normalizeRelativePath(".\u{0301}"), [".\u{0301}"])
    XCTAssertEqual(
      try HarnessAdapterPathValidator.normalizeRelativePath("..\u{0301}"), ["..\u{0301}"])
    XCTAssertEqual(
      try HarnessAdapterPathValidator.normalizeRelativePath(
        "a\u{0600}/", allowDirectoryMarker: true),
      ["a\u{0600}"])

    for badTarget in ["/\u{0301}etc", "dir//\u{0301}x"] {
      XCTAssertThrowsError(
        try HarnessAdapterPathValidator.parseRelativeSymlinkTarget(badTarget), badTarget)
    }
    XCTAssertThrowsError(
      try HarnessAdapterPathValidator.validateLexicalSymlinkContainment(
        target: "../\u{0301}pwn", parentComponents: [], contextPath: "link")
    ) { err in
      XCTAssertTrue(err is HarnessAdapterPathValidator.PathResolutionError, "\(err)")
    }
    XCTAssertThrowsError(
      try HarnessAdapterPathValidator.validateLexicalSymlinkContainment(
        target: "../../\u{0301}pwn", parentComponents: ["a"], contextPath: "a/link")
    ) { err in
      XCTAssertTrue(err is HarnessAdapterPathValidator.PathResolutionError, "\(err)")
    }
    let parsed = try HarnessAdapterPathValidator.parseRelativeSymlinkTarget("realdir\u{0600}/")
    XCTAssertEqual(parsed.segments, ["realdir\u{0600}"])
    XCTAssertTrue(parsed.trailingSlash)

    XCTAssertTrue(
      HarnessAdapterPathValidator.isStrictlyInside(
        realPath: "/tmp/root/\u{0301}child", realRoot: "/tmp/root"))
    XCTAssertFalse(
      HarnessAdapterPathValidator.isStrictlyInside(
        realPath: "/tmp/root2/child", realRoot: "/tmp/root"))
    XCTAssertFalse(
      HarnessAdapterPathValidator.isStrictlyInside(realPath: "/tmp/root", realRoot: "/tmp/root"))
    XCTAssertFalse(
      HarnessAdapterPathValidator.isStrictlyInside(
        realPath: "/tmp/caf\u{00E9}/x", realRoot: "/tmp/cafe\u{0301}"))
    XCTAssertTrue(HarnessAdapterPathValidator.isStrictlyInside(realPath: "/child", realRoot: "/"))
  }

  func testEnvValidatorEnforcesASCIIKeyAndExpandedForbiddenLists() throws {
    let badKeys = [
      "", "1ABC", "A B", "A=B", "BASH_FUNC_ls%%", "あ",
      "ZDOTDIR", "zdotdir", "FPATH", "NODE_TLS_REJECT_UNAUTHORIZED", "NODE_EXTRA_CA_CERTS",
      "OPENSSL_CONF", "HTTPS_PROXY", "NO_PROXY", "SSL_CERT_FILE", "GIT_SSH_COMMAND",
      "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS", "PERLLIB", "SSH_ASKPASS",
      "SHELLOPTS", "BASHOPTS", "PS4", "PROMPT_COMMAND", "CDPATH",
      "SSLKEYLOGFILE", "CURL_HOME", "XDG_CONFIG_HOME",
      "PERL5OPT", "RUBYOPT", "GIT_CONFIG", "GIT_CONFIG_COUNT", "GIT_EXTERNAL_DIFF", "git_dir",
      "OPENSSL_CONF_INCLUDE", "NODE_COMPILE_CACHE", "NODE_REDIRECT_WARNINGS", "node_options",
      "npm_config_cache",
    ]
    for key in badKeys {
      XCTAssertThrowsError(try HarnessAdapterEnvValidator.validate([key: "v"]), key) { err in
        guard case .invalidEnvironmentVariable = err as? HarnessAdapterError else {
          return XCTFail("expected invalidEnvironmentVariable for \(key), got \(err)")
        }
      }
    }
    for badVal in ["ok\u{0007}", "line1\nline2", "has\0nul"] {
      XCTAssertThrowsError(try HarnessAdapterEnvValidator.validate(["SAFE": badVal])) { err in
        guard case .invalidEnvironmentVariable = err as? HarnessAdapterError else {
          return XCTFail("expected invalidEnvironmentVariable, got \(err)")
        }
      }
    }
    _ = try HarnessAdapterEnvValidator.validate([
      "NODE_ENV": "production",
      "DISABLE_MCP_CONFIG_FILTERING": "true",
      "_OK_1": "val",
    ])
  }

  func testRedactForErrorAndErrorDescriptionStripSecretsAndControlChars() {
    let basic = HarnessAdapterURLPolicy.redactForError(
      "https://user:s3cr3t@cdn.example.com/a.zip?sig=tok&jwt=abc#frag")
    XCTAssertEqual(basic, "https://cdn.example.com/a.zip")

    let multiAt = HarnessAdapterURLPolicy.redactForError("https://u:p@ss@host.example/x")
    XCTAssertEqual(multiAt, "https://host.example/x")

    let combining = HarnessAdapterURLPolicy.redactForError(
      "https://user:sec@\u{0301}cdn.example.com/a.zip?\u{0301}sig=tok#\u{0301}frag")
    XCTAssertEqual(combining, "https://\u{0301}cdn.example.com/a.zip")

    let urlErr = HarnessAdapterError.insecureURL(
      "https://u:pw@host.example/a\n\u{202E}b.zip?token=xyz")
    let urlDesc = urlErr.errorDescription ?? ""
    XCTAssertTrue(urlDesc.contains("https://host.example/ab.zip"), urlDesc)
    XCTAssertFalse(urlDesc.contains("pw"))
    XCTAssertFalse(urlDesc.contains("token"))
    XCTAssertFalse(urlDesc.contains("\n"))
    XCTAssertFalse(urlDesc.contains("\u{202E}"))

    let longErr = HarnessAdapterError.invalidRegistryFormat(
      "head\n\u{202E}mid" + String(repeating: "a", count: 800))
    let longDesc = longErr.errorDescription ?? ""
    XCTAssertTrue(longDesc.contains("head mid"), longDesc)
    XCTAssertFalse(longDesc.contains("\n"))
    XCTAssertFalse(longDesc.contains("\u{202E}"))
    XCTAssertLessThan(longDesc.unicodeScalars.count, 600)
  }

  func testValidateSymlinksAndRemoveTreeHandleDeepHierarchyAndLongUTF8Names() throws {
    let base = TestScratch.caseDir
    let baseFD = Darwin.open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(baseFD, 0)
    defer { Darwin.close(baseFD) }

    let deepName = "deep-tree"
    let depth = 260
    try buildDeepTree(parentFD: baseFD, rootName: deepName, segment: "ddddd", depth: depth)
    defer { try? HarnessAdapterPersistence.removeTreeRelative(parentFD: baseFD, name: deepName) }

    let deepURL = base.appendingPathComponent(deepName, isDirectory: true)
    try HarnessAdapterPathValidator.validateSymlinks(under: deepURL)
    try assertDeepFileReturnsPathTooLong(deepURL: deepURL, depth: depth)
    try HarnessAdapterPersistence.removeTreeRelative(parentFD: baseFD, name: deepName)
    XCTAssertFalse(FileManager.default.fileExists(atPath: deepURL.path))

    let longDir = base.appendingPathComponent("long-utf8", isDirectory: true)
    try FileManager.default.createDirectory(at: longDir, withIntermediateDirectories: true)
    let longName = String(repeating: "あ", count: 100)
    XCTAssertEqual(longName.utf8.count, 300)
    try Data("ok".utf8).write(to: longDir.appendingPathComponent(longName))
    let longFD = Darwin.open(longDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(longFD, 0)
    defer { Darwin.close(longFD) }
    let names = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: longFD)
    XCTAssertEqual(names, [longName])
    XCTAssertEqual(try HarnessAdapterPathValidator.listDirectoryNames(dirFD: longFD), [longName])

    let symRoot = base.appendingPathComponent("sym-bounce-direct", isDirectory: true)
    try FileManager.default.createDirectory(
      at: symRoot.appendingPathComponent("r"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: symRoot.appendingPathComponent("d1/d2"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: symRoot.appendingPathComponent("r/ok"))
    try FileManager.default.createSymbolicLink(
      atPath: symRoot.appendingPathComponent("d1/d2/to_r").path, withDestinationPath: "../../r")
    try FileManager.default.createSymbolicLink(
      atPath: symRoot.appendingPathComponent("d1/d2/bounce").path,
      withDestinationPath: "to_r/../../sym-bounce-direct/r/ok")
    XCTAssertThrowsError(try HarnessAdapterPathValidator.validateSymlinks(under: symRoot)) { err in
      XCTAssertEqual(
        err as? HarnessAdapterPathValidator.PathResolutionError,
        .escapedRoot(viaSymlink: true))
    }
  }

  func testZipLittleEndianReadersAndZip64ExtraSupportNonZeroStartIndexSlices() throws {
    let raw = Data([
      0xEE, 0xEE, 0xEE,
      0x34, 0x12,
      0x78, 0x56, 0x34, 0x12,
      0x01, 0x00, 0x10, 0x00,
      0x10, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
      0x20, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
    ])
    let slice = raw.dropFirst(3)
    XCTAssertEqual(slice.startIndex, 3)
    XCTAssertEqual(HarnessZipArchive.readUInt16LE(slice, at: 0), 0x1234)
    XCTAssertEqual(HarnessZipArchive.readUInt32LE(slice, at: 2), 0x1234_5678)

    let extraSlice = raw.dropFirst(9)
    XCTAssertEqual(extraSlice.startIndex, 9)
    let z64 = try HarnessZipArchive.resolveZip64Extra(
      extraSlice, uncomp32: 0xFFFF_FFFF, comp32: 0xFFFF_FFFF, lhOffset32: 0, diskStart16: 0)
    XCTAssertEqual(z64.uncompressedSize, 0x0000_0001_0000_0010)
    XCTAssertEqual(z64.compressedSize, 0x0000_0002_0000_0020)
  }

  private func assertDeepFileReturnsPathTooLong(deepURL: URL, depth: Int) throws {
    let deepFD = Darwin.open(deepURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(deepFD, 0)
    defer { Darwin.close(deepFD) }
    let realDeep = try XCTUnwrap(HarnessPOSIXConfinement.resolvedPath(forFD: deepFD))
    let components = Array(repeating: "ddddd", count: depth) + ["leaf.txt"]
    let relPath = components.joined(separator: "/")
    XCTAssertThrowsError(
      try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: components, rootFD: deepFD, realRoot: realDeep)
    ) { err in
      XCTAssertEqual(
        err as? HarnessAdapterPathValidator.PathResolutionError,
        .pathTooLong(path: relPath, viaSymlink: false))
    }
  }

  private func buildDeepTree(
    parentFD: Int32, rootName: String, segment: String, depth: Int
  ) throws {
    XCTAssertEqual(mkdirat(parentFD, rootName, 0o700), 0)
    var curFD = openat(parentFD, rootName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(curFD, 0)
    defer { if curFD >= 0 { Darwin.close(curFD) } }
    for _ in 0..<depth {
      XCTAssertEqual(mkdirat(curFD, segment, 0o700), 0)
      let nextFD = openat(curFD, segment, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
      XCTAssertGreaterThanOrEqual(nextFD, 0)
      Darwin.close(curFD)
      curFD = nextFD
    }
    let fileFD = openat(curFD, "leaf.txt", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    XCTAssertGreaterThanOrEqual(fileFD, 0)
    Darwin.close(fileFD)
    XCTAssertEqual(symlinkat("leaf.txt", curFD, "leaf-link"), 0)
    XCTAssertEqual(fchmod(curFD, 0o555), 0)
  }
}
