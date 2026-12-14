import CryptoKit
import Darwin
import Foundation
import OrbeTestSupport

@testable import Orbe

/// ACP アダプタ関連テストの共有足場（スタブ HTTP/NPX seam・管理導入物/パッケージ生成・実行ファイル生成）。
enum HarnessAdapterTestSupport {
  static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  @discardableResult
  static func makeExecutable(
    in dir: URL,
    name: String,
    body: String = "#!/bin/sh\nexit 0\n",
    mode: mode_t = 0o755
  ) throws -> URL {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try Data(body.utf8).write(to: url)
    try FileManager.default.setAttributes(
      [.posixPermissions: Int(mode)], ofItemAtPath: url.path)
    return url
  }

  static func makeBinaryEntry(
    kind: HarnessAgentKind = .claude,
    version: String = "1.0.0",
    archiveURL: String = "https://example.com/adapter.zip",
    sha256: String,
    cmd: String = "bin/adapter"
  ) -> HarnessRegistryEntry {
    HarnessRegistryEntry(
      kind: kind,
      id: kind.registryId,
      name: kind.registryId,
      version: HarnessSemVer(strict: version)!,
      description: nil,
      license: nil,
      repositoryURL: nil,
      websiteURL: nil,
      licenseURL: nil,
      distribution: .binary(
        .init(
          platform: HarnessAdapterPersistence.supportedPlatform,
          archiveURL: URL(string: archiveURL)!,
          sha256: sha256,
          cmd: cmd,
          args: ["--stdio"],
          env: [:]
        ))
    )
  }

  static func makeNPXEntry(
    kind: HarnessAgentKind = .codex,
    version: String = "1.0.0",
    packageName: String = "@scope/codex-acp",
    args: [String] = ["--acp"],
    env: [String: String] = [:]
  ) -> HarnessRegistryEntry {
    let semVer = HarnessSemVer(strict: version)!
    return HarnessRegistryEntry(
      kind: kind,
      id: kind.registryId,
      name: kind.registryId,
      version: semVer,
      description: nil,
      license: nil,
      repositoryURL: nil,
      websiteURL: nil,
      licenseURL: nil,
      distribution: .npx(.init(packageName: packageName, version: semVer, args: args, env: env))
    )
  }

  struct ManagedBinarySeed {
    var kind: HarnessAgentKind = .claude
    var version = "1.0.0"
    var cmd = "bin/adapter"
    var args: [String] = ["--acp"]
    var env: [String: String] = [:]
    var mode: mode_t = 0o755
    var body = "#!/bin/sh\nexit 0\n"
  }

  static func currentGenerationDir(for kind: HarnessAgentKind, in adaptersDir: URL) throws -> URL {
    let kindDir = adaptersDir.appendingPathComponent(kind.rawValue, isDirectory: true)
    let pointerURL = kindDir.appendingPathComponent(
      HarnessAdapterPersistence.currentPointerFileName)
    let data = try Data(contentsOf: pointerURL)
    let pointer = try JSONDecoder().decode(HarnessAdapterCurrentPointer.self, from: data)
    return
      kindDir
      .appendingPathComponent(HarnessAdapterPersistence.versionsDirectoryName, isDirectory: true)
      .appendingPathComponent(pointer.generation, isDirectory: true)
  }

  private static func writeCurrentPointer(
    for kind: HarnessAgentKind,
    generation: String,
    in kindDir: URL
  ) throws {
    let pointer = HarnessAdapterCurrentPointer(
      schemaVersion: HarnessAdapterCurrentPointer.currentSchemaVersion,
      kind: kind,
      generation: generation
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(pointer)
    try data.write(
      to: kindDir.appendingPathComponent(HarnessAdapterPersistence.currentPointerFileName),
      options: .atomic)
  }

  @discardableResult
  static func seedManagedBinary(
    in adaptersDir: URL,
    seed: ManagedBinarySeed = ManagedBinarySeed()
  ) throws -> HarnessManagedAdapterManifest {
    let generation = UUID().uuidString
    let kindDir = adaptersDir.appendingPathComponent(seed.kind.rawValue, isDirectory: true)
    let genDir =
      kindDir
      .appendingPathComponent(HarnessAdapterPersistence.versionsDirectoryName, isDirectory: true)
      .appendingPathComponent(generation, isDirectory: true)
    let payloadDir = genDir.appendingPathComponent("payload", isDirectory: true)
    let targetURL = payloadDir.appendingPathComponent(seed.cmd)
    try FileManager.default.createDirectory(
      at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(seed.body.utf8).write(to: targetURL)
    try FileManager.default.setAttributes(
      [.posixPermissions: Int(seed.mode)], ofItemAtPath: targetURL.path)

    let manifest = HarnessManagedAdapterManifest(
      schemaVersion: HarnessManagedAdapterManifest.currentSchemaVersion,
      kind: seed.kind,
      registryId: seed.kind.registryId,
      version: HarnessSemVer(strict: seed.version)!,
      installedAtMillis: 1_700_000_000_000,
      distribution: .binary(
        .init(
          platform: HarnessAdapterPersistence.supportedPlatform,
          archiveURL: "https://example.com/\(seed.kind.registryId).zip",
          sha256: String(repeating: "a", count: 64),
          cmd: seed.cmd,
          args: seed.args,
          env: seed.env
        ))
    )
    try HarnessAdapterPersistence.writeManifest(
      manifest, to: genDir.appendingPathComponent("manifest.json"))
    try writeCurrentPointer(for: seed.kind, generation: generation, in: kindDir)
    return manifest
  }

  struct ManagedNPXSeed {
    var kind: HarnessAgentKind = .codex
    var version = "1.0.0"
    var packageName = "@scope/codex-acp"
    var binRel = "dist/index.js"
    var runtime: HarnessNPXRuntime = .node
    var args: [String] = []
    var env: [String: String] = [:]
    var mode: mode_t = 0o644
  }

  @discardableResult
  static func seedManagedNPX(
    in adaptersDir: URL,
    seed: ManagedNPXSeed = ManagedNPXSeed()
  ) throws -> HarnessManagedAdapterManifest {
    let generation = UUID().uuidString
    let kindDir = adaptersDir.appendingPathComponent(seed.kind.rawValue, isDirectory: true)
    let genDir =
      kindDir
      .appendingPathComponent(HarnessAdapterPersistence.versionsDirectoryName, isDirectory: true)
      .appendingPathComponent(generation, isDirectory: true)
    let payloadDir = genDir.appendingPathComponent("payload", isDirectory: true)
    try writeNPXPackage(
      in: payloadDir,
      spec: NPXPackageSpec(
        name: seed.packageName, version: seed.version,
        binJSON: "\"\(seed.binRel)\"", entryPath: seed.binRel,
        entryBody: "console.log('ok')\n", entryMode: seed.mode))
    let manifest = HarnessManagedAdapterManifest(
      schemaVersion: HarnessManagedAdapterManifest.currentSchemaVersion,
      kind: seed.kind,
      registryId: seed.kind.registryId,
      version: HarnessSemVer(strict: seed.version)!,
      installedAtMillis: 1_700_000_000_000,
      distribution: .npx(
        .init(
          packageName: seed.packageName,
          entryRelativePath: "node_modules/\(seed.packageName)/\(seed.binRel)",
          runtime: seed.runtime,
          args: seed.args,
          env: seed.env
        ))
    )
    try HarnessAdapterPersistence.writeManifest(
      manifest, to: genDir.appendingPathComponent("manifest.json"))
    try writeCurrentPointer(for: seed.kind, generation: generation, in: kindDir)
    return manifest
  }

  struct NPXPackageSpec {
    var name: String
    var version: String
    var binJSON: String
    var entryPath: String?
    var entryBody = "console.log('ok')\n"
    var entryMode: mode_t = 0o644
  }

  @discardableResult
  static func writeNPXPackage(in payloadDir: URL, spec: NPXPackageSpec) throws -> URL {
    let pkgDir =
      payloadDir
      .appendingPathComponent("node_modules", isDirectory: true)
      .appendingPathComponent(spec.name, isDirectory: true)
    try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
    let json = #"{"name":"\#(spec.name)","version":"\#(spec.version)","bin":\#(spec.binJSON)}"#
    try Data(json.utf8).write(to: pkgDir.appendingPathComponent("package.json"))
    if let entryPath = spec.entryPath {
      let entryURL = pkgDir.appendingPathComponent(entryPath)
      try FileManager.default.createDirectory(
        at: entryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(spec.entryBody.utf8).write(to: entryURL)
      try FileManager.default.setAttributes(
        [.posixPermissions: Int(spec.entryMode)], ofItemAtPath: entryURL.path)
    }
    return pkgDir
  }

  @MainActor
  static func makeTestAdapterManager(
    adaptersFolder: (@Sendable () -> URL?)? = nil,
    transport: (any HarnessAdapterHTTPTransport)? = nil,
    npxRunner: (any HarnessAdapterNPXRunner)? = nil,
    pathProvider: @escaping @Sendable () -> String = { ShellPATH.shared.value(wait: .settled) },
    isKindInUse: @escaping @MainActor @Sendable (HarnessAgentKind) -> Bool = { _ in false },
    canMutateAdapters: @escaping @MainActor @Sendable () -> Bool = { true }
  ) -> HarnessAdapterManager {
    HarnessAdapterManager(
      adaptersFolder: adaptersFolder,
      transport: transport,
      npxRunner: npxRunner,
      pathProvider: pathProvider,
      isKindInUse: isKindInUse,
      canMutateAdapters: canMutateAdapters
    )
  }

  static func makeToolchainDir(
    named name: String = "toolchain",
    includeNode: Bool = true,
    includeNpm: Bool = true,
    npmBody: String = "#!/bin/sh\nexit 0\n"
  ) throws -> URL {
    let dir = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if includeNode { _ = try makeExecutable(in: dir, name: "node") }
    if includeNpm { _ = try makeExecutable(in: dir, name: "npm", body: npmBody) }
    return dir
  }
}

/// テスト用の `HarnessAdapterHTTPTransport` スタブ。
final class StubHarnessAdapterHTTPTransport: HarnessAdapterHTTPTransport, @unchecked Sendable {
  typealias FetchHandler = @Sendable (URL, Int64) async throws -> Data
  typealias DownloadHandler =
    @Sendable (URL, URL, Int64, @escaping @Sendable (HarnessAdapterTransferProgress) -> Void)
    async throws -> Int64

  private let fetchHandler: FetchHandler
  private let downloadHandler: DownloadHandler

  init(
    fetch: @escaping FetchHandler = { _, _ in throw HarnessAdapterError.networkBlockedInTest },
    download: @escaping DownloadHandler = { _, _, _, _ in
      throw HarnessAdapterError.networkBlockedInTest
    }
  ) {
    self.fetchHandler = fetch
    self.downloadHandler = download
  }

  func fetchData(from url: URL, maxBytes: Int64) async throws -> Data {
    try await fetchHandler(url, maxBytes)
  }

  func downloadFile(
    from url: URL,
    to destination: URL,
    maxBytes: Int64,
    onProgress: @escaping @Sendable (HarnessAdapterTransferProgress) -> Void
  ) async throws -> Int64 {
    try await downloadHandler(url, destination, maxBytes, onProgress)
  }
}

/// テスト用の `HarnessAdapterNPXRunner` スタブ。
final class StubHarnessAdapterNPXRunner: HarnessAdapterNPXRunner, @unchecked Sendable {
  struct Invocation: Sendable {
    let pinnedPackage: String
    let payloadDirectory: URL
    let cacheDirectory: URL
    let npmExecutable: String
    let environment: [String: String]
  }

  private let handler: @Sendable (Invocation) async throws -> Void
  let invocations = LockedBox<[Invocation]>([])

  init(_ handler: @escaping @Sendable (Invocation) async throws -> Void) {
    self.handler = handler
  }

  func installPackage(
    pinnedPackage: String,
    payloadDirectory: URL,
    cacheDirectory: URL,
    npmExecutable: String,
    environment: [String: String]
  ) async throws {
    let inv = Invocation(
      pinnedPackage: pinnedPackage,
      payloadDirectory: payloadDirectory,
      cacheDirectory: cacheDirectory,
      npmExecutable: npmExecutable,
      environment: environment
    )
    invocations.mutate { $0.append(inv) }
    try await handler(inv)
  }
}
