import Foundation

/// 公式 ACP Registry（安定版チャネル）の取得と `HarnessJSONValue` ベースの厳密解析。
/// 対象 3 CLI（`claude-acp` / `codex-acp` / `antigravity-acp`）のみを個別 `Result` で隔離し、
/// `binary` キー存在時は対象プラットフォーム欠落・型不正・検証失敗のいずれでも `npx` へフォールバックしない。
struct HarnessRegistryClient: Sendable {
  static let defaultRegistryURL = URL(
    string: "https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json")!

  static var defaultTargetPlatform: String? {
    #if arch(arm64)
      return HarnessAdapterPersistence.supportedPlatform
    #else
      return nil
    #endif
  }

  let registryURL: URL
  let targetPlatform: String?
  let maxBytes: Int64
  let transport: any HarnessAdapterHTTPTransport

  init(
    registryURL: URL = HarnessRegistryClient.defaultRegistryURL,
    targetPlatform: String? = HarnessRegistryClient.defaultTargetPlatform,
    maxBytes: Int64 = URLSessionHarnessAdapterHTTPTransport.defaultMaxDataBytes,
    transport: (any HarnessAdapterHTTPTransport)? = nil
  ) {
    self.registryURL = registryURL
    self.targetPlatform = targetPlatform
    self.maxBytes = maxBytes
    self.transport = transport ?? HarnessAdapterHTTPTransportFactory.make()
  }

  func fetch(now: Date = Date()) async throws -> HarnessRegistrySnapshot {
    let validated = try HarnessAdapterURLPolicy.validateHTTPS(registryURL)
    let data = try await transport.fetchData(from: validated, maxBytes: maxBytes)
    return try parse(data: data, fetchedAt: now)
  }

  func parse(data: Data, fetchedAt: Date = Date()) throws -> HarnessRegistrySnapshot {
    try Self.parse(data: data, targetPlatform: targetPlatform, fetchedAt: fetchedAt)
  }

  static func parse(
    data: Data,
    targetPlatform: String? = defaultTargetPlatform,
    fetchedAt: Date = Date()
  ) throws -> HarnessRegistrySnapshot {
    guard let rootValue = HarnessJSONValue.parse(line: data),
      case .object(let root) = rootValue
    else {
      throw HarnessAdapterError.invalidRegistryFormat("トップレベルが JSON オブジェクトではありません")
    }
    guard case .array(let agentValues) = root["agents"] else {
      throw HarnessAdapterError.invalidRegistryFormat("agents 配列が欠落または不正です")
    }

    let schemaVersion = root["version"]?.stringValue
    var matched: [HarnessAgentKind: [String: HarnessJSONValue]] = [:]
    var duplicates: Set<HarnessAgentKind> = []

    for value in agentValues {
      guard case .object(let obj) = value,
        case .string(let id) = obj["id"],
        let kind = HarnessAgentKind.from(registryId: id)
      else { continue }
      if matched[kind] != nil {
        duplicates.insert(kind)
      } else {
        matched[kind] = obj
      }
    }

    var entries: [HarnessAgentKind: Result<HarnessRegistryEntry, HarnessAdapterError>] = [:]
    for kind in HarnessAgentKind.allCases {
      if duplicates.contains(kind) {
        entries[kind] = .failure(.duplicateRegistryEntry(kind.registryId))
      } else if let obj = matched[kind] {
        entries[kind] = parseEntry(obj, kind: kind, targetPlatform: targetPlatform)
      } else {
        entries[kind] = .failure(.missingRegistryEntry(kind.registryId))
      }
    }
    return HarnessRegistrySnapshot(
      schemaVersion: schemaVersion,
      fetchedAt: fetchedAt,
      entries: entries
    )
  }

  private static func parseEntry(
    _ obj: [String: HarnessJSONValue],
    kind: HarnessAgentKind,
    targetPlatform: String?
  ) -> Result<HarnessRegistryEntry, HarnessAdapterError> {
    guard let targetPlatform else {
      return .failure(.unsupportedPlatform("Apple Silicon macOS（darwin-aarch64）のみ対応しています"))
    }
    do {
      guard case .string(let rawVersion) = obj["version"],
        let version = HarnessSemVer(strict: rawVersion)
      else {
        throw HarnessAdapterError.invalidRegistryFormat(
          "\(kind.registryId) の version が厳密な X.Y.Z 形式ではありません")
      }
      guard case .object(let distObj) = obj["distribution"] else {
        throw HarnessAdapterError.invalidRegistryFormat(
          "\(kind.registryId) の distribution がオブジェクトではありません")
      }

      let distribution = try parseDistribution(
        distObj, kind: kind, version: version, targetPlatform: targetPlatform)
      let name =
        HarnessTextSanitizer.sanitizeOptionalTitle(obj["name"]?.stringValue) ?? kind.registryId
      let description = HarnessTextSanitizer.sanitizeOptionalTitle(
        obj["description"]?.stringValue, limit: HarnessTextSanitizer.maxToolTitleLimit)
      let license = HarnessTextSanitizer.sanitizeOptionalTitle(obj["license"]?.stringValue)

      return .success(
        HarnessRegistryEntry(
          kind: kind,
          id: kind.registryId,
          name: name,
          version: version,
          description: description,
          license: license,
          repositoryURL: HarnessAdapterURLPolicy.optionalHTTPS(obj["repository"]?.stringValue),
          websiteURL: HarnessAdapterURLPolicy.optionalHTTPS(obj["website"]?.stringValue),
          licenseURL: HarnessAdapterURLPolicy.optionalHTTPS(obj["license_url"]?.stringValue),
          distribution: distribution
        ))
    } catch let error as HarnessAdapterError {
      return .failure(error)
    } catch {
      return .failure(.invalidRegistryFormat(error.localizedDescription))
    }
  }

  private static func parseDistribution(
    _ distObj: [String: HarnessJSONValue],
    kind: HarnessAgentKind,
    version: HarnessSemVer,
    targetPlatform: String
  ) throws -> HarnessAdapterDistribution {
    if let binaryValue = distObj["binary"] {
      guard case .object(let binaryMap) = binaryValue else {
        throw HarnessAdapterError.invalidRegistryFormat(
          "\(kind.registryId) の binary 配布がオブジェクトではありません")
      }
      guard let targetValue = binaryMap[targetPlatform] else {
        throw HarnessAdapterError.unsupportedPlatform(
          "\(kind.registryId) の binary 配布に \(targetPlatform) が含まれていません")
      }
      guard case .object(let targetObj) = targetValue else {
        throw HarnessAdapterError.invalidRegistryFormat(
          "\(kind.registryId) の \(targetPlatform) 配布がオブジェクトではありません")
      }
      return .binary(try parseBinary(targetObj, platform: targetPlatform))
    }

    if let npxValue = distObj["npx"] {
      guard case .object(let npxObj) = npxValue else {
        throw HarnessAdapterError.invalidRegistryFormat(
          "\(kind.registryId) の npx 配布がオブジェクトではありません")
      }
      return .npx(try parseNPX(npxObj, version: version))
    }

    throw HarnessAdapterError.unsupportedDistribution(kind)
  }

  private static func parseBinary(
    _ obj: [String: HarnessJSONValue],
    platform: String
  ) throws -> HarnessAdapterDistribution.Binary {
    guard case .string(let rawArchive) = obj["archive"] else {
      throw HarnessAdapterError.invalidRegistryFormat("binary.archive が欠落または文字列ではありません")
    }
    let (archiveURL, _) = try HarnessAdapterURLPolicy.validateArchiveURL(rawArchive)

    guard case .string(let rawSHA) = obj["sha256"] else {
      throw HarnessAdapterError.invalidChecksum("binary.sha256 が欠落または文字列ではありません")
    }
    let sha256 = try HarnessAdapterIntegrity.normalizeSHA256(rawSHA)

    guard case .string(let rawCmd) = obj["cmd"] else {
      throw HarnessAdapterError.invalidRegistryFormat("binary.cmd が欠落または文字列ではありません")
    }
    let cmd = try HarnessAdapterPathValidator.normalizeRelativePathString(rawCmd)

    let args = try parseOptionalArgs(obj["args"])
    let env = try parseOptionalEnv(obj["env"])
    return HarnessAdapterDistribution.Binary(
      platform: platform,
      archiveURL: archiveURL,
      sha256: sha256,
      cmd: cmd,
      args: args,
      env: env
    )
  }

  private static func parseNPX(
    _ obj: [String: HarnessJSONValue],
    version: HarnessSemVer
  ) throws -> HarnessAdapterDistribution.NPX {
    guard case .string(let rawPackage) = obj["package"] else {
      throw HarnessAdapterError.invalidRegistryFormat("npx.package が欠落または文字列ではありません")
    }
    let spec = try HarnessAdapterPackageSpec.parse(rawPackage)
    let args = try parseOptionalArgs(obj["args"])
    let env = try parseOptionalEnv(obj["env"])
    return try spec.pinned(matching: version, args: args, env: env)
  }

  private static func parseOptionalArgs(_ value: HarnessJSONValue?) throws -> [String] {
    guard let value else { return [] }
    guard case .array(let items) = value else {
      throw HarnessAdapterError.invalidRegistryFormat("args は文字列配列である必要があります")
    }
    var result: [String] = []
    result.reserveCapacity(items.count)
    for item in items {
      guard case .string(let s) = item else {
        throw HarnessAdapterError.invalidRegistryFormat("args に文字列以外の要素があります")
      }
      result.append(s)
    }
    return try HarnessAdapterEnvValidator.validateArguments(result)
  }

  private static func parseOptionalEnv(_ value: HarnessJSONValue?) throws -> [String: String] {
    guard let value else { return [:] }
    guard case .object(let map) = value else {
      throw HarnessAdapterError.invalidRegistryFormat("env は文字列辞書である必要があります")
    }
    var result: [String: String] = [:]
    result.reserveCapacity(map.count)
    for (key, val) in map {
      guard case .string(let s) = val else {
        let safeKey = HarnessTextSanitizer.sanitizeTitle(key)
        throw HarnessAdapterError.invalidRegistryFormat("env.\(safeKey) が文字列ではありません")
      }
      result[key] = s
    }
    return try HarnessAdapterEnvValidator.validate(result)
  }
}
