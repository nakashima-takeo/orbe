import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TestIsolationTests: OrbeTestCase {

  @MainActor
  func testTerminalPasteboardIsNotTheGeneralPasteboard() {
    XCTAssertNotEqual(Ghostty.pasteboard.name, NSPasteboard.general.name)
    XCTAssertNotEqual(AppPasteboard.current.name, NSPasteboard.general.name)
    XCTAssertEqual(AppPasteboard.current.name, Ghostty.pasteboard.name)
    AppPasteboard.copy("isolated-app-copy")
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), "isolated-app-copy")
    HarnessSettingsContext.defaultCopyToClipboard("isolated-harness-copy")
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), "isolated-harness-copy")
  }

  func testThePointerIsNeverHiddenForSwiftUIHover() throws {
    XCTAssertTrue(
      CursorVisibility.isPinned,
      "+[NSCursor _isHidden] が無く、ポインタの非表示を固定できていない。SwiftUI のホバーがポインタの非表示を読む方法が"
        + "変わったので、何を読むかを調べて、TestIsolation の CursorVisibility を作り直す")
    let method = try XCTUnwrap(class_getClassMethod(NSCursor.self, CursorVisibility.selector))
    typealias IsHidden = @convention(c) (AnyClass, Selector) -> Bool
    let isHidden = unsafeBitCast(method_getImplementation(method), to: IsHidden.self)
    XCTAssertFalse(isHidden(NSCursor.self, CursorVisibility.selector), "差し替えた実装が、非表示ではないと答える")
  }

  func testBundledResourcesRootIsManaged() throws {
    let dir = TestScratch.caseDir
    let root = try XCTUnwrap(BundledResources.root)
    XCTAssertEqual(root.path, dir.appendingPathComponent("resources").path)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: root.path), [], "層1 の既定 conf も不在")
  }

  func testPerCaseOverridesPointIntoCaseDir() throws {
    let dir = TestScratch.caseDir
    XCTAssertEqual(dir.deletingLastPathComponent().path, TestIsolation.stateDir.path)
    for url in [
      WorkspacePersistence.fileURLOverride, SettingsPersistence.fileURLOverride,
      AppStatePersistence.fileURLOverride, GuiConfig.fileURLOverride,
      AgentPluginInstaller.stablePluginDirOverride, BundledResources.root,
      CustomSoundStore.directoryURLOverride,
      HomeFolder.urlOverride, AgentSessionLog.fileURLOverride, Config.userFileURLOverride,
      Trash.directoryOverride,
    ] {
      let url = try XCTUnwrap(url, "per-test の override が張られていない")
      XCTAssertEqual(url.deletingLastPathComponent().path, dir.path)
    }
    let harnessConversations = try XCTUnwrap(
      HarnessConversationPersistence.folderOverride,
      "ハーネス会話 DB の override が張られていない")
    let harnessConfig = try XCTUnwrap(
      HarnessConfigPersistence.folderOverride,
      "ハーネス設定 DB の override が張られていない")
    let harnessParent = harnessConversations.deletingLastPathComponent()
    XCTAssertEqual(harnessConversations.lastPathComponent, "conversations")
    XCTAssertEqual(harnessConfig.lastPathComponent, "config")
    XCTAssertEqual(harnessConfig.deletingLastPathComponent().path, harnessParent.path)
    XCTAssertEqual(harnessParent.lastPathComponent, "harness")
    XCTAssertEqual(harnessParent.deletingLastPathComponent().path, dir.path)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: harnessParent.path),
      "ハーネス DB のフォルダは開始時点で事前作成しない")
    let harnessAdapters = try XCTUnwrap(
      HarnessAdapterPersistence.folderOverride,
      "ハーネスアダプタの override が張られていない")
    XCTAssertEqual(harnessAdapters.lastPathComponent, "adapters")
    XCTAssertEqual(harnessAdapters.deletingLastPathComponent().path, harnessParent.path)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: harnessAdapters.path),
      "ハーネスアダプタのフォルダは開始時点で事前作成しない")
    XCTAssertTrue(
      HarnessAdapterHTTPTransportFactory.make() is BlockedHarnessAdapterHTTPTransport,
      "ハーネスアダプタ HTTP 転送は毎テスト遮断 seam へ差し替えられている")
    XCTAssertTrue(
      HarnessAdapterNPXRunnerFactory.make() is BlockedHarnessAdapterNPXRunner,
      "ハーネスアダプタ npx 導入ランナーは毎テスト遮断 seam へ差し替えられている")
    XCTAssertTrue(
      HarnessUsageProviderFactory.make(adapterResolver: .init()) is BlockedHarnessUsageProvider,
      "プラン使用量の未接続時取得は毎テスト遮断 seam へ差し替えられている")
    XCTAssertTrue(
      HarnessModelProbeProviderFactory.make(adapterResolver: .init())
        is BlockedHarnessModelProbeProvider,
      "モデル候補の未接続時取得は毎テスト遮断 seam へ差し替えられている")
    XCTAssertTrue(
      AppPreferences.current is InMemoryPreferences,
      "UserDefaults は毎テストのインメモリ実装へ差し替えられている")
    let updaterService = UpdaterService()
    XCTAssertTrue(
      UpdateBackendFactory.make(userDriver: updaterService.driver, delegate: updaterService)
        is FakeUpdateBackend,
      "Sparkle 更新バックエンドは毎テストの Fake へ差し替えられている")
    let ghosttyUser = try XCTUnwrap(Config.userFileURLOverride)
    XCTAssertFalse(FileManager.default.fileExists(atPath: ghosttyUser.path), "user 層は不在＝読まれない")
  }

  func testBeginCaseResetsPreferencesAndUpdateBackendToFreshIsolatedDefaults() throws {
    let initial = try XCTUnwrap(AppPreferences.current as? InMemoryPreferences)
    XCTAssertNil(initial.bool(forKey: "OrbeUpdateAutoDownload"))
    XCTAssertNil(initial.string(forKey: "AppleInterfaceStyle"))
    initial.set(false, forKey: "OrbeUpdateAutoDownload")
    initial.set("Dark", forKey: "AppleInterfaceStyle")
    let customBackend = FakeUpdateBackend(automaticallyChecksForUpdates: false)
    UpdateBackendFactory.makeOverride = { _, _ in customBackend }

    TestIsolation.endCase()
    TestIsolation.beginCase()

    let reset = try XCTUnwrap(AppPreferences.current as? InMemoryPreferences)
    XCTAssertFalse(reset === initial, "beginCase ごとに新しいインメモリ設定へ差し替わる")
    XCTAssertNil(reset.bool(forKey: "OrbeUpdateAutoDownload"))
    XCTAssertNil(reset.string(forKey: "AppleInterfaceStyle"))
    let service = UpdaterService()
    let backend = try XCTUnwrap(
      UpdateBackendFactory.make(userDriver: service.driver, delegate: service)
        as? FakeUpdateBackend)
    XCTAssertFalse(backend === customBackend, "beginCase ごとに既定の FakeUpdateBackend 生成へ戻る")
    XCTAssertTrue(backend.automaticallyChecksForUpdates)
  }

  func testScratchRootIsCreatedByMkdtempWithinPathLimit() {
    let root = TestScratch.root
    var isDir: ObjCBool = false
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir))
    XCTAssertTrue(isDir.boolValue)
    XCTAssertTrue(root.lastPathComponent.hasPrefix("orbe-t-"), root.lastPathComponent)
    XCTAssertNotEqual(root.lastPathComponent, "orbe-t-XXXXXX")
    XCTAssertLessThanOrEqual(root.path.utf8.count, TestIsolation.maxRootPathBytes)
  }

  func testOnlyAGhThatATestPlacesIsResolved() throws {
    XCTAssertNil(GitHubCLI().resolveGh(), "PATH の既知の場所に開発者の gh が入っていない")
    var availability: GitHubAvailability?
    GitHubCLI().probe(cwd: TestScratch.caseDir.path, isGitHub: true) { availability = $0 }
    waitUntil(10) { availability != nil }
    XCTAssertEqual(availability, .ghMissing)

    let environment = ProcessInfo.processInfo.environment
    let config = try XCTUnwrap(environment["GH_CONFIG_DIR"])
    XCTAssertEqual(
      URL(fileURLWithPath: config).deletingLastPathComponent().path, TestIsolation.stateDir.path)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: config), [], "空の設定")
    for key in ["GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"] {
      XCTAssertNil(environment[key], "\(key) が残っていない")
    }
  }

  func testCaseDirIsFreshForEachTest() throws {
    let dir = TestScratch.caseDir
    let previous = try XCTUnwrap(TestScratch.previousCaseDir, "直前のテストへ配った記録が無い")
    XCTAssertNotEqual(dir.path, previous.path, "前のテストと同じディレクトリを使い回している")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: previous.path),
      "前のテストのディレクトリが残っている＝後始末が効いていない")
    XCTAssertEqual(
      Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)),
      ["resources"],
      "配られた直後のディレクトリは、ハーネスが用意する空の同梱リソース根だけを持つ")
  }

  func testHarnessSocketDirectoryPointsToScratchRoot() throws {
    let base = try XCTUnwrap(HarnessSocketDirectory.baseOverride)
    XCTAssertEqual(base.path, TestScratch.root.path)
    let alloc = try HarnessSocketDirectory.allocate()
    defer { HarnessSocketDirectory.cleanup(alloc) }
    XCTAssertNil(alloc.ownedDirectory)
    XCTAssertEqual(
      URL(fileURLWithPath: alloc.socketPath).deletingLastPathComponent().path, base.path)
    XCTAssertLessThanOrEqual(alloc.socketPath.utf8.count, HarnessSocketDirectory.maxSunPathBytes)
  }
}
