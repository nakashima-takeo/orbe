import Foundation

/// チーム共有補完の対象ファイル。`CaseIterable` 順が追記順・表示順の正本。
enum HarnessSharedInstructionFile: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
  case claudeMd = "CLAUDE.md"
  case agentsMd = "AGENTS.md"
}

/// チーム共有ファイルの CLI 別読込方針。
enum HarnessSharedInstructionMode: String, Codable, Equatable, Hashable, Sendable {
  case cliNative = "cli-native"
  case orbeAppend = "orbe-append"
}

enum HarnessInstructionScope: Equatable, Hashable, Sendable {
  case global
  case repository(HarnessGitCommonDir)
  case workspace(UUID)
}

enum HarnessSharedPolicyScope: Equatable, Hashable, Sendable {
  case global
  case repository(HarnessGitCommonDir)
}

struct HarnessSharedPolicyKey: Equatable, Hashable, Sendable {
  let file: HarnessSharedInstructionFile
  let agent: HarnessAgentKind
}

enum HarnessSharedPolicySource: Equatable, Sendable {
  case repositoryOverride(HarnessGitCommonDir)
  case global
  case `default`
}

struct HarnessResolvedSharedPolicy: Equatable, Sendable {
  static let defaultPolicy = HarnessResolvedSharedPolicy(
    mode: .cliNative,
    source: .default,
    globalMode: nil,
    repositoryOverride: nil
  )

  let mode: HarnessSharedInstructionMode
  let source: HarnessSharedPolicySource
  let globalMode: HarnessSharedInstructionMode?
  let repositoryOverride: HarnessSharedInstructionMode?

  static func resolve(
    file: HarnessSharedInstructionFile,
    agent: HarnessAgentKind,
    commonDir: HarnessGitCommonDir?,
    global: [HarnessSharedPolicyKey: HarnessSharedInstructionMode],
    repository: [HarnessGitCommonDir: [HarnessSharedPolicyKey: HarnessSharedInstructionMode]]
  ) -> HarnessResolvedSharedPolicy {
    let key = HarnessSharedPolicyKey(file: file, agent: agent)
    let globalValue = global[key]
    let repositoryValue = commonDir.flatMap { repository[$0]?[key] }
    if let commonDir, let repositoryValue {
      return HarnessResolvedSharedPolicy(
        mode: repositoryValue,
        source: .repositoryOverride(commonDir),
        globalMode: globalValue,
        repositoryOverride: repositoryValue
      )
    }
    if let globalValue {
      return HarnessResolvedSharedPolicy(
        mode: globalValue,
        source: .global,
        globalMode: globalValue,
        repositoryOverride: nil
      )
    }
    return defaultPolicy
  }
}

struct HarnessConfigInstructionState: Equatable, Sendable {
  static let empty = HarnessConfigInstructionState()

  var globalInstruction: String?
  var repositoryInstructions: [HarnessGitCommonDir: String]
  var workspaceInstructions: [UUID: String]
  var globalSharedPolicies: [HarnessSharedPolicyKey: HarnessSharedInstructionMode]
  var repositorySharedPolicies:
    [HarnessGitCommonDir: [HarnessSharedPolicyKey: HarnessSharedInstructionMode]]

  init(
    globalInstruction: String? = nil,
    repositoryInstructions: [HarnessGitCommonDir: String] = [:],
    workspaceInstructions: [UUID: String] = [:],
    globalSharedPolicies: [HarnessSharedPolicyKey: HarnessSharedInstructionMode] = [:],
    repositorySharedPolicies:
      [HarnessGitCommonDir: [HarnessSharedPolicyKey: HarnessSharedInstructionMode]] = [:]
  ) {
    self.globalInstruction = globalInstruction
    self.repositoryInstructions = repositoryInstructions
    self.workspaceInstructions = workspaceInstructions
    self.globalSharedPolicies = globalSharedPolicies
    self.repositorySharedPolicies = repositorySharedPolicies
  }
}

/// UTF-8 バイト列および `unicodeScalars` 基準の指示テキスト検証・正規化。
enum HarnessInstructionText {
  enum SharedFileDecodeResult: Equatable, Sendable {
    case success(String)
    case failure(HarnessCatalogDiagnostic)
  }

  static let maxBytes = HarnessFileConfinement.Limits.maxMarkdownBytes

  /// OS の Unicode 版更新による DB 検証揺れを避けるため、Unicode `White_Space` 固定 25 スカラーで判定する。
  static func isWhitespaceOrNewline(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 0x0009...0x000D, 0x0020, 0x0085, 0x00A0, 0x1680,
      0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
      true
    default:
      false
    }
  }

  static func trimUnicodeWhitespace(_ text: String) -> String {
    let scalars = text.unicodeScalars
    var start = scalars.startIndex
    while start < scalars.endIndex, isWhitespaceOrNewline(scalars[start]) {
      scalars.formIndex(after: &start)
    }
    var end = scalars.endIndex
    while end > start {
      let prev = scalars.index(before: end)
      guard isWhitespaceOrNewline(scalars[prev]) else { break }
      end = prev
    }
    if start == scalars.startIndex && end == scalars.endIndex {
      return text
    }
    return String(scalars[start..<end])
  }

  static func normalizeLineEndings(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
    guard bytes.contains(0x0D) else { return Array(bytes) }
    var output: [UInt8] = []
    output.reserveCapacity(bytes.count)
    var index = bytes.startIndex
    while index < bytes.endIndex {
      let byte = bytes[index]
      if byte == 0x0D {
        output.append(0x0A)
        let next = bytes.index(after: index)
        if next < bytes.endIndex, bytes[next] == 0x0A {
          index = bytes.index(after: next)
        } else {
          index = next
        }
      } else {
        output.append(byte)
        index = bytes.index(after: index)
      }
    }
    return output
  }

  static func normalizeLineEndings(_ text: String) -> String {
    let bytes = Array(text.utf8)
    guard bytes.contains(0x0D) else { return text }
    let normalized = normalizeLineEndings(bytes[...])
    return String(validating: normalized, as: UTF8.self) ?? text
  }

  static func normalizeForPrompt(_ text: String) -> String {
    trimUnicodeWhitespace(normalizeLineEndings(text))
  }

  static func decodeSharedFile(data: Data) -> SharedFileDecodeResult {
    guard data.count <= maxBytes else {
      return .failure(.error(.fileTooLarge, "ファイルサイズが上限（1 MiB）を超えています。"))
    }
    let bytes = Array(data)
    guard !bytes.contains(0x00) else {
      return .failure(.error(.forbiddenCharacter, "NUL バイトは使用できません。"))
    }
    let bodySlice: ArraySlice<UInt8>
    if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
      bodySlice = bytes.dropFirst(3)
    } else {
      bodySlice = bytes[...]
    }
    let normalized = normalizeLineEndings(bodySlice)
    guard let decoded = String(validating: normalized, as: UTF8.self) else {
      return .failure(.error(.invalidUTF8, "UTF-8 として解釈できないバイト列が含まれています。"))
    }
    return .success(decoded)
  }

  static func isValidStoredInstruction(_ text: String) -> Bool {
    let utf8Count = text.utf8.count
    guard utf8Count > 0, utf8Count <= maxBytes else { return false }
    guard !text.utf8.contains(0x00) else { return false }
    return !trimUnicodeWhitespace(text).isEmpty
  }

  static func isValidUserRoot(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    let pathBytes = url.path.utf8
    return pathBytes.first == UInt8(ascii: "/") && !pathBytes.contains(0x00)
  }
}
