import Foundation

/// 厳密な `X.Y.Z` 形式のセマンティックバージョン（先頭ゼロは `0` のみ許可）。
struct HarnessSemVer: Equatable, Hashable, Comparable, Codable, CustomStringConvertible, Sendable {
  let major: Int
  let minor: Int
  let patch: Int

  init(major: Int, minor: Int, patch: Int) {
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  init?(strict raw: String) {
    let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3,
      let major = Self.parseComponent(parts[0]),
      let minor = Self.parseComponent(parts[1]),
      let patch = Self.parseComponent(parts[2])
    else { return nil }
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  var isValid: Bool { major >= 0 && minor >= 0 && patch >= 0 }

  var description: String { "\(major).\(minor).\(patch)" }

  static func < (lhs: HarnessSemVer, rhs: HarnessSemVer) -> Bool {
    if lhs.major != rhs.major { return lhs.major < rhs.major }
    if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
    return lhs.patch < rhs.patch
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let raw = try container.decode(String.self)
    guard let parsed = HarnessSemVer(strict: raw) else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "invalid strict semver: \(raw)")
    }
    self = parsed
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(description)
  }

  private static func parseComponent(_ part: Substring) -> Int? {
    guard !part.isEmpty else { return nil }
    if part.count > 1, part.first == "0" { return nil }
    guard part.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else {
      return nil
    }
    guard let value = Int(part), value >= 0 else { return nil }
    return value
  }
}

/// `binary` 配布でサポートするアーカイブ形式。
enum HarnessArchiveFormat: Equatable, Sendable {
  case zip
  case tarGz

  var stagingFileName: String {
    switch self {
    case .zip: "download.zip"
    case .tarGz: "download.tar.gz"
    }
  }
}

/// `npx` 配布アダプタの起動ランタイム種別。
enum HarnessNPXRuntime: String, Equatable, Codable, Sendable {
  case node
  case direct
}

/// 公式 ACP Registry から解析した配布仕様。
enum HarnessAdapterDistribution: Equatable, Sendable {
  struct Binary: Equatable, Sendable {
    let platform: String
    let archiveURL: URL
    let sha256: String
    let cmd: String
    let args: [String]
    let env: [String: String]
  }

  struct NPX: Equatable, Sendable {
    let packageName: String
    let version: HarnessSemVer
    let args: [String]
    let env: [String: String]

    var pinnedPackage: String { "\(packageName)@\(version)" }
  }

  case binary(Binary)
  case npx(NPX)
}

/// 公式 ACP Registry の対象 CLI エントリ。
struct HarnessRegistryEntry: Equatable, Sendable {
  let kind: HarnessAgentKind
  let id: String
  let name: String
  let version: HarnessSemVer
  let description: String?
  let license: String?
  let repositoryURL: URL?
  let websiteURL: URL?
  let licenseURL: URL?
  let distribution: HarnessAdapterDistribution
}

/// 公式 ACP Registry の取得スナップショット。対象 3 CLI を個別に隔離保持する。
struct HarnessRegistrySnapshot: Equatable, Sendable {
  let schemaVersion: String?
  let fetchedAt: Date
  let entries: [HarnessAgentKind: Result<HarnessRegistryEntry, HarnessAdapterError>]

  func entry(for kind: HarnessAgentKind) -> HarnessRegistryEntry? {
    guard case .success(let entry) = entries[kind] else { return nil }
    return entry
  }

  func result(for kind: HarnessAgentKind) -> Result<HarnessRegistryEntry, HarnessAdapterError> {
    entries[kind] ?? .failure(.missingRegistryEntry(kind.registryId))
  }
}

/// 管理導入マニフェスト内の配布記録。
enum HarnessManagedDistribution: Equatable, Codable, Sendable {
  struct Binary: Equatable, Codable, Sendable {
    let platform: String
    let archiveURL: String
    let sha256: String
    /// `payload/` からの正規化相対パス。
    let cmd: String
    let args: [String]
    let env: [String: String]
  }

  struct NPX: Equatable, Codable, Sendable {
    let packageName: String
    /// `payload/` からの正規化相対パス（`node_modules/<packageName>/` 配下）。
    let entryRelativePath: String
    let runtime: HarnessNPXRuntime
    let args: [String]
    let env: [String: String]
  }

  case binary(Binary)
  case npx(NPX)

  private enum CodingKeys: String, CodingKey {
    case type
    case platform, archiveURL, sha256, cmd, args, env
    case packageName, entryRelativePath, runtime
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "binary":
      self = .binary(
        Binary(
          platform: try c.decode(String.self, forKey: .platform),
          archiveURL: try c.decode(String.self, forKey: .archiveURL),
          sha256: try c.decode(String.self, forKey: .sha256),
          cmd: try c.decode(String.self, forKey: .cmd),
          args: try c.decode([String].self, forKey: .args),
          env: try c.decode([String: String].self, forKey: .env)
        ))
    case "npx":
      self = .npx(
        NPX(
          packageName: try c.decode(String.self, forKey: .packageName),
          entryRelativePath: try c.decode(String.self, forKey: .entryRelativePath),
          runtime: try c.decode(HarnessNPXRuntime.self, forKey: .runtime),
          args: try c.decode([String].self, forKey: .args),
          env: try c.decode([String: String].self, forKey: .env)
        ))
    default:
      throw DecodingError.dataCorruptedError(
        forKey: .type, in: c, debugDescription: "unknown distribution type: \(type)")
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .binary(let bin):
      try c.encode("binary", forKey: .type)
      try c.encode(bin.platform, forKey: .platform)
      try c.encode(bin.archiveURL, forKey: .archiveURL)
      try c.encode(bin.sha256, forKey: .sha256)
      try c.encode(bin.cmd, forKey: .cmd)
      try c.encode(bin.args, forKey: .args)
      try c.encode(bin.env, forKey: .env)
    case .npx(let npx):
      try c.encode("npx", forKey: .type)
      try c.encode(npx.packageName, forKey: .packageName)
      try c.encode(npx.entryRelativePath, forKey: .entryRelativePath)
      try c.encode(npx.runtime, forKey: .runtime)
      try c.encode(npx.args, forKey: .args)
      try c.encode(npx.env, forKey: .env)
    }
  }
}

/// `harness/adapters/<kind>/current.json` の永続形式（`schemaVersion = 1`）。
struct HarnessAdapterCurrentPointer: Equatable, Codable, Sendable {
  static let currentSchemaVersion = 1

  let schemaVersion: Int
  let kind: HarnessAgentKind
  let generation: String

  func isValid(for expectedKind: HarnessAgentKind) -> Bool {
    guard schemaVersion == Self.currentSchemaVersion, kind == expectedKind else {
      return false
    }
    return Self.isCanonicalUUID(generation)
  }

  static func isCanonicalUUID(_ raw: String) -> Bool {
    guard let uuid = UUID(uuidString: raw) else { return false }
    return raw.utf8.elementsEqual(uuid.uuidString.utf8)
  }
}

/// `harness/adapters/<kind>/versions/<UUID>/manifest.json` の永続形式（`schemaVersion = 1`）。
struct HarnessManagedAdapterManifest: Equatable, Codable, Sendable {
  typealias Distribution = HarnessManagedDistribution

  static let currentSchemaVersion = 1

  let schemaVersion: Int
  let kind: HarnessAgentKind
  let registryId: String
  let version: HarnessSemVer
  let installedAtMillis: Int64
  let distribution: Distribution
}

/// 導入済み版と Registry 最新版の比較結果。
enum HarnessAdapterUpdateState: Equatable, Sendable {
  case updateAvailable(installed: HarnessSemVer, latest: HarnessSemVer)
  case upToDate(version: HarnessSemVer)
  case aheadOfRegistry(installed: HarnessSemVer, latest: HarnessSemVer)

  static func evaluate(
    installed: HarnessSemVer,
    available: HarnessSemVer
  ) -> HarnessAdapterUpdateState {
    if installed < available { return .updateAvailable(installed: installed, latest: available) }
    if installed == available { return .upToDate(version: installed) }
    return .aheadOfRegistry(installed: installed, latest: available)
  }
}

/// `ShellPATH` 上の Node.js ツールチェーン検出結果。
struct HarnessNodeToolchain: Equatable, Sendable {
  let node: String?
  let npm: String?

  static func resolve(in path: String) -> HarnessNodeToolchain {
    HarnessNodeToolchain(
      node: HarnessProcess.resolveExecutable("node", path: path),
      npm: HarnessProcess.resolveExecutable("npm", path: path)
    )
  }

  var missingForNPXInstall: [String] {
    var missing: [String] = []
    if node == nil { missing.append("node") }
    if npm == nil { missing.append("npm") }
    return missing
  }
}

/// 管理導入先 `harness/adapters/<kind>/` の検査状態。
enum HarnessManagedAdapterState: Equatable, Sendable {
  case notInstalled
  case installed(HarnessManagedAdapterManifest)
  case corrupt(HarnessAdapterError)
}

/// 解決器が採用した起動元。
enum HarnessAdapterSource: Equatable, Sendable {
  case custom(command: String)
  case managed(HarnessManagedAdapterManifest)
  case shellPATH(executable: String, arguments: [String])
}

/// アダプタの解決結果。
enum HarnessAdapterResolution: Equatable, Sendable {
  case launchable(HarnessAdapterSource)
  /// どの起動元でも解決できず、導入の操作が進行中。起動コマンドの解決は導入の完了を待つ。
  case installing
  case failed(HarnessAdapterError)
}

/// アダプタ 1 種別の診断結果スナップショット。
struct HarnessAdapterStatus: Equatable, Sendable {
  let kind: HarnessAgentKind
  let customCommand: String?
  let managedState: HarnessManagedAdapterState
  let detectedPath: String?
  let nodeToolchain: HarnessNodeToolchain
  let resolution: HarnessAdapterResolution
  let updateState: HarnessAdapterUpdateState?

  var activeSource: HarnessAdapterSource? {
    if case .launchable(let source) = resolution { return source }
    return nil
  }

  var resolutionError: HarnessAdapterError? {
    if case .failed(let error) = resolution { return error }
    return nil
  }

  /// 使えるか（起動できる、または導入中）。
  var isAvailable: Bool { resolutionError == nil }
}

/// HTTP ダウンロードの転送進捗。
struct HarnessAdapterTransferProgress: Equatable, Sendable {
  let bytesReceived: Int64
  let totalBytes: Int64?
}

/// アダプタ導入・更新・削除の進捗通知。
struct HarnessAdapterProgress: Equatable, Sendable {
  enum Phase: Equatable, Sendable {
    case downloading(bytesReceived: Int64, totalBytes: Int64?)
    case verifying
    case extracting(entriesProcessed: Int, totalEntries: Int?)
    case installingPackage
    case activating
    case removing

    private var orderRank: Int {
      switch self {
      case .downloading: 0
      case .verifying: 1
      case .extracting, .installingPackage: 2
      case .activating, .removing: 3
      }
    }

    func isMonotonicAfter(_ previous: Phase) -> Bool {
      guard self != previous else { return false }
      switch (previous, self) {
      case (.downloading(let oldBytes, _), .downloading(let newBytes, _)):
        return newBytes >= oldBytes
      case (.extracting(let oldDone, let oldTotal), .extracting(let newDone, let newTotal)):
        if newDone > oldDone { return true }
        if newDone == oldDone { return oldTotal == nil && newTotal != nil }
        return false
      default:
        return orderRank > previous.orderRank
      }
    }
  }

  let kind: HarnessAgentKind
  let phase: Phase
}
