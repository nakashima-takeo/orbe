import OrbeTestSupport
import XCTest

@testable import Orbe

final class CompletionShimTests: OrbeTestCase {
  private static let shimDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("app/zsh")

  private var home: URL!
  private var log: URL!

  override func setUpWithError() throws {
    home = TestScratch.caseDir
      .appendingPathComponent("CompletionShimTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    log = home.appendingPathComponent("source-order.log")
  }

  private func writeRc(_ name: String, in dir: URL, marker: String, extra: String = "") throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let content = "echo \(marker) >> \"\(log.path)\"\n" + extra
    try Data(content.utf8).write(to: dir.appendingPathComponent(name))
  }

  private func sourceOrder() -> [String] {
    guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").map(String.init)
  }

  private static let probe = """
    print -r -- "TAB:${${(z)$(bindkey '^I')}[2]}"
    print -r -- "CR:${${(z)$(bindkey '^M')}[2]}"
    print -r -- "FB:${_ORBE_TAB_FALLBACK-unset}"
    print -r -- "LI:${widgets[zle-line-init]-unset}"
    print -r -- "ZDOTDIR:${ZDOTDIR-unset}"
    print -r -- "OUZ:${ORBE_USER_ZDOTDIR-unset}"
    print -r -- "CHILD:$(/bin/sh -c 'echo "${ZDOTDIR-unset} ${ORBE_USER_ZDOTDIR-unset}"')"
    print -r -- "HOOK:${precmd_functions[(I)_orbe_bootstrap]}/${+functions[_orbe_bootstrap]}"
    print -r -- "G:${(k)parameters[(I)_orbe_*]}"
    print -r -- "WSRC:${functions_source[_orbe_complete]-unset}"
    """

  private func runZsh(
    extraEnv: [String: String] = [:], login: Bool = false, interactive: Bool = true
  ) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    var args = ["-o", "NO_GLOBAL_RCS"]
    if login { args.append("-l") }
    if interactive { args.append("-i") }
    process.arguments = args
    var env = [
      "HOME": home.path,
      "TERM": "dumb",
      "PATH": "/usr/bin:/bin",
      "ZDOTDIR": Self.shimDir.path,
      "ORBE_SOCK": home.appendingPathComponent("nosock").path,
      "ORBE_TAB": "1",
    ]
    env.merge(extraEnv) { _, new in new }
    process.environment = env
    process.currentDirectoryURL = home
    let stdin = Pipe()
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    try process.run()
    try stdin.fileHandleForWriting.write(contentsOf: Data((Self.probe + "\n").utf8))
    try stdin.fileHandleForWriting.close()
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
  }

  private func assertProbe(_ out: String, contains line: String, _ message: String = "") {
    XCTAssertTrue(
      out.split(separator: "\n").map(String.init).contains(line),
      "expected \"\(line)\" in:\n\(out)\n\(message)")
  }

  func testPlainHomeSourcesUserRcAndBindsWidgets() throws {
    try writeRc(".zshenv", in: home, marker: "user-zshenv")
    try writeRc(".zshrc", in: home, marker: "user-zshrc")
    let out = try runZsh()
    XCTAssertEqual(sourceOrder(), ["user-zshenv", "user-zshrc"])
    assertProbe(out, contains: "TAB:_orbe_complete")
    assertProbe(out, contains: "CR:_orbe_accept_line")
    assertProbe(out, contains: "ZDOTDIR:unset", "元の env に無かった ZDOTDIR は unset へ復元")
    assertProbe(out, contains: "OUZ:unset", "ORBE_USER_ZDOTDIR は shim が読んだ時点で消える")
  }

  func testLateBindingPluginFallsBackViaOrbeTab() throws {
    try writeRc(
      ".zshrc", in: home, marker: "user-zshrc",
      extra: "my-tab() { :; }\nzle -N my-tab\nbindkey '^I' my-tab\n")
    let out = try runZsh()
    assertProbe(out, contains: "TAB:_orbe_complete", "全 startup file の後に bind＝後勝ち")
    assertProbe(out, contains: "FB:my-tab", "既存 bind はフォールバックへ退避")
  }

  func testOrbeUserZdotdirPassthrough() throws {
    let cfg = home.appendingPathComponent("cfg")
    try writeRc(".zshenv", in: cfg, marker: "cfg-zshenv")
    try writeRc(".zshrc", in: cfg, marker: "cfg-zshrc")
    let out = try runZsh(extraEnv: ["ORBE_USER_ZDOTDIR": cfg.path])
    XCTAssertEqual(sourceOrder(), ["cfg-zshenv", "cfg-zshrc"])
    assertProbe(out, contains: "ZDOTDIR:\(cfg.path)", "ユーザー値へ復元")
  }

  func testZdotdirUserLoginShellSourcesAllRcFromUserDirAndBindsWidgets() throws {
    let cfg = home.appendingPathComponent("cfg")
    try writeRc(".zshenv", in: home, marker: "user-zshenv", extra: "export ZDOTDIR=\"$HOME/cfg\"\n")
    try writeRc(".zprofile", in: cfg, marker: "cfg-zprofile")
    try writeRc(".zshrc", in: cfg, marker: "cfg-zshrc")
    try writeRc(".zlogin", in: cfg, marker: "cfg-zlogin")
    let out = try runZsh(login: true)
    XCTAssertEqual(sourceOrder(), ["user-zshenv", "cfg-zprofile", "cfg-zshrc", "cfg-zlogin"])
    assertProbe(out, contains: "TAB:_orbe_complete")
    assertProbe(out, contains: "CR:_orbe_accept_line")
    assertProbe(out, contains: "ZDOTDIR:\(cfg.path)", "ユーザーが設定した ZDOTDIR のまま終わる")
  }

  func testUserAliasesDoNotBreakWidgetInstall() throws {
    try writeRc(
      ".zshenv", in: home, marker: "user-zshenv",
      extra: "alias builtin=echo\nalias source=echo\nalias local=echo\n")
    let out = try runZsh()
    assertProbe(out, contains: "TAB:_orbe_complete")
    assertProbe(
      out, contains: "LI:user:_orbe_line_init", "zle-line-init のチェーンが Orbe の widget になっている")
  }

  func testBootstrapHookLeavesNoTraceAfterFirstPrompt() throws {
    let out = try runZsh()
    assertProbe(out, contains: "TAB:_orbe_complete", "フックは一度は走っている")
    assertProbe(out, contains: "HOOK:0/0", "precmd_functions / 関数のどちらにも残らない")
    assertProbe(out, contains: "G:", "shim の一時変数（_orbe_*）が残らない")
  }

  func testWidgetIsSourcedByAbsolutePathEvenWhenUserRcRecreatesFunctionRecords() throws {
    try writeRc(
      ".zshrc", in: home, marker: "user-zshrc",
      extra: "functions[_orbe_bootstrap]=\"$functions[_orbe_bootstrap]\"\n")
    try writeRc("orbe-completion.zsh", in: home, marker: "trap-widget")
    let out = try runZsh()
    XCTAssertEqual(sourceOrder(), ["user-zshrc"], "cwd の同名ファイルは source されない")
    assertProbe(out, contains: "TAB:_orbe_complete")
    assertProbe(
      out, contains: "WSRC:\(Self.shimDir.resolvingSymlinksInPath().path)/orbe-completion.zsh",
      "widget は shim dir の絶対パスで source される")
  }

  private func assertRecoveredToHome(_ out: String) {
    XCTAssertEqual(sourceOrder(), ["user-zshenv", "user-zshrc"], "ユーザー値ではないので home 扱い")
    assertProbe(out, contains: "TAB:_orbe_complete")
    assertProbe(out, contains: "CR:_orbe_accept_line")
    assertProbe(out, contains: "ZDOTDIR:unset")
    assertProbe(out, contains: "OUZ:unset")
    assertProbe(out, contains: "HOOK:0/0", "フックが precmd_functions / 関数のどちらにも残らない")
  }

  func testOrbeUserZdotdirPointingAtAnotherOrbeShimDirRecoversToHome() throws {
    let other = home.appendingPathComponent("Other.app/Contents/Resources/zsh")
    try FileManager.default.createDirectory(
      at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: Self.shimDir, to: other)
    let otherZshenv = other.appendingPathComponent(".zshenv")
    let shim = try String(contentsOf: otherZshenv, encoding: .utf8)
    try Data(("echo other-shim-zshenv >> \"\(log.path)\"\n" + shim).utf8).write(to: otherZshenv)
    try writeRc(".zshenv", in: home, marker: "user-zshenv")
    try writeRc(".zshrc", in: home, marker: "user-zshrc")
    let out = try runZsh(extraEnv: ["ORBE_USER_ZDOTDIR": other.path])
    assertRecoveredToHome(out)
  }

  func testEmptyOrbeUserZdotdirRecoversToHome() throws {
    try writeRc(".zshenv", in: home, marker: "user-zshenv")
    try writeRc(".zshrc", in: home, marker: "user-zshrc")
    let out = try runZsh(extraEnv: ["ORBE_USER_ZDOTDIR": ""])
    assertRecoveredToHome(out)
  }

  func testNonInteractiveLoginShellSourcesZloginAndLeavesNoShimInChildEnv() throws {
    try writeRc(".zshenv", in: home, marker: "user-zshenv")
    try writeRc(".zprofile", in: home, marker: "user-zprofile")
    try writeRc(".zshrc", in: home, marker: "user-zshrc")
    try writeRc(".zlogin", in: home, marker: "user-zlogin")
    let out = try runZsh(login: true, interactive: false)
    XCTAssertEqual(sourceOrder(), ["user-zshenv", "user-zprofile", "user-zlogin"])
    assertProbe(out, contains: "CHILD:unset unset", "子プロセスの env に shim の痕跡が無い")
  }

  func testRepositoryShimDirIsIdentifiedByTheSameMarkerOnBothSides() throws {
    XCTAssertTrue(CompletionShim.isShimDirectory(Self.shimDir.path))
    let zshenv = try String(
      contentsOf: Self.shimDir.appendingPathComponent(".zshenv"), encoding: .utf8)
    XCTAssertTrue(zshenv.contains("orbe-completion.zsh"))
  }

  private func makeShimDir(named name: String) throws -> String {
    let dir = home.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data().write(to: dir.appendingPathComponent("orbe-completion.zsh"))
    return dir.path
  }

  private func installFakeBundle() throws -> String {
    let root = home.appendingPathComponent("bundle")
    let shim = try makeShimDir(named: "bundle/zsh")
    try Data().write(to: URL(fileURLWithPath: shim).appendingPathComponent(".zshenv"))
    BundledResources.root = root
    return shim
  }

  func testUserZdotdirPrefersInheritedZdotdir() {
    let user = home.appendingPathComponent("cfg").path
    XCTAssertEqual(
      CompletionShim.userZdotdir(in: ["ZDOTDIR": user, "ORBE_USER_ZDOTDIR": "/elsewhere"]), user)
  }

  func testUserZdotdirIsNilWhenOnlyEmptyOrShimValuesInherited() throws {
    let parentShim = try makeShimDir(named: "parent-shim")
    XCTAssertNil(CompletionShim.userZdotdir(in: [:]))
    XCTAssertNil(CompletionShim.userZdotdir(in: ["ZDOTDIR": "", "ORBE_USER_ZDOTDIR": ""]))
    XCTAssertNil(
      CompletionShim.userZdotdir(in: ["ZDOTDIR": parentShim, "ORBE_USER_ZDOTDIR": parentShim]))
  }

  func testEnvironmentIsNotChangedWithoutBundledShim() {
    XCTAssertEqual(CompletionShim.environmentChanges(in: ["ZDOTDIR": home.path]), [:])
  }

  func testEnvironmentChangesKeepOrbeUserZdotdirWhenInheritedZdotdirIsShimDir() throws {
    let bundled = try installFakeBundle()
    let parentShim = try makeShimDir(named: "parent-shim")
    let user = home.appendingPathComponent("cfg").path
    XCTAssertEqual(
      CompletionShim.environmentChanges(in: ["ZDOTDIR": parentShim, "ORBE_USER_ZDOTDIR": user]),
      ["ZDOTDIR": bundled, "ORBE_USER_ZDOTDIR": user])
  }

  func testEnvironmentChangesUnsetOrbeUserZdotdirWhenOnlyContaminatedValuesInherited() throws {
    let bundled = try installFakeBundle()
    let parentShim = try makeShimDir(named: "parent-shim")
    XCTAssertEqual(
      CompletionShim.environmentChanges(
        in: ["ZDOTDIR": parentShim, "ORBE_USER_ZDOTDIR": parentShim]),
      ["ZDOTDIR": bundled, "ORBE_USER_ZDOTDIR": nil], "汚染値を子の shim へ通さない")
  }
}
