import Darwin
import Foundation

extension HarnessExtensionPackageReader {
  enum ContainerKind: Equatable, Sendable {
    case plugins
    case standaloneSkills
    case pluginSkills
  }

  /// コンテナ直下の候補。`prefailure` は本文を読まずに不正と確定した理由。
  struct Candidate: Equatable, Sendable {
    let name: String
    let nameBytes: [UInt8]
    let prefailure: HarnessFileConfinement.Failure?
  }

  struct ContainerScan: Equatable, Sendable {
    let candidates: [Candidate]
    let incomplete: Bool
    let diagnostics: [HarnessExtensionDiagnostic]
  }

  private static let localhostBytes = Array("localhost".utf8)

  /// ローカル `file://` URL を検証し、末尾 `/`（`"/"` 除く）を除いた UTF-8 パスを返す。
  static func validatedUserRootPath(_ url: URL) -> String? {
    guard url.isFileURL else { return nil }
    let absolute = url.absoluteURL
    guard absolute.user(percentEncoded: true) == nil,
      absolute.password(percentEncoded: true) == nil,
      absolute.port == nil,
      absolute.query(percentEncoded: true) == nil,
      absolute.fragment(percentEncoded: true) == nil
    else { return nil }
    if let host = absolute.host(percentEncoded: true), !host.isEmpty {
      guard isASCIILocalhost(host) else { return nil }
    }
    guard hasValidEncodedPath(absolute.path(percentEncoded: true)) else { return nil }
    let decoded = Array(absolute.path(percentEncoded: false).utf8)
    guard decoded.first == 0x2F, !decoded.contains(0x00) else { return nil }
    var end = decoded.count
    while end > 1, decoded[end - 1] == 0x2F {
      end -= 1
    }
    return String(validating: decoded[..<end], as: UTF8.self)
  }

  /// 生エントリ 4,096 件で打ち切り、候補は生 UTF-8 バイト列昇順で先頭 512 件だけを保持する。ドットファイルは無視する。
  func scanContainer(_ kind: ContainerKind) -> ContainerScan {
    let dir: UnsafeMutablePointer<DIR>
    do {
      dir = try HarnessFileConfinement.duplicateAndOpenDir(fd)
    } catch {
      let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
      return ContainerScan(
        candidates: [], incomplete: true, diagnostics: [.fromConfinement(failure)])
    }
    defer { closedir(dir) }

    var rawCount = 0
    var candidates: [Candidate] = []
    var hitLimit = false
    var incomplete = false
    var diagnostics: [HarnessExtensionDiagnostic] = []
    do {
      while let bytes = try HarnessFileConfinement.nextDirectoryEntryBytes(dir) {
        if HarnessPOSIXConfinement.isDotOrDotDot(bytes) { continue }
        rawCount += 1
        guard rawCount <= HarnessFileConfinement.Limits.maxLayerRawEntries else {
          hitLimit = true
          break
        }
        if bytes.first == UInt8(ascii: ".") { continue }
        guard !bytes.contains(0), let name = String(validating: bytes, as: UTF8.self) else {
          HarnessExtensionDiagnostic.appendBounded(
            Self.invalidUTF8EntryDiagnostic(bytes), into: &diagnostics)
          continue
        }
        if let candidate = classify(name: name, bytes: bytes, kind: kind) {
          Self.insertBounded(candidate, into: &candidates, hitLimit: &hitLimit)
        }
      }
    } catch {
      incomplete = true
      let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
      HarnessExtensionDiagnostic.appendBounded(.fromConfinement(failure), into: &diagnostics)
    }
    if hitLimit {
      incomplete = true
      HarnessExtensionDiagnostic.appendBounded(
        .error(
          .entryLimitExceeded,
          "エントリ数が上限（走査 4,096 件／候補 512 件）を超えたため走査を打ち切りました。"),
        into: &diagnostics)
    }
    return ContainerScan(candidates: candidates, incomplete: incomplete, diagnostics: diagnostics)
  }

  private func classify(name: String, bytes: [UInt8], kind: ContainerKind) -> Candidate? {
    var lst = stat()
    guard fstatat(fd, name, &lst, AT_SYMLINK_NOFOLLOW) == 0 else {
      if errno == ENOENT { return nil }
      let failure = HarnessFileConfinement.mapErrno(errno, whenSymlink: false)
      return Candidate(name: name, nameBytes: bytes, prefailure: failure)
    }
    switch lst.st_mode & S_IFMT {
    case S_IFDIR:
      return Candidate(name: name, nameBytes: bytes, prefailure: nil)
    case S_IFREG:
      guard source == .repository, Self.isValidEntryName(name, kind: kind) else { return nil }
      return Candidate(name: name, nameBytes: bytes, prefailure: .notADirectory)
    case S_IFLNK:
      return classifySymlink(name: name, bytes: bytes, kind: kind)
    default:
      return Candidate(name: name, nameBytes: bytes, prefailure: .unsupportedFileType)
    }
  }

  /// リポジトリ層ではシンボリックリンクを不正候補として露出し、信頼済み時の同名ユーザー層プラグインへの暗黙の切替を防ぐ。
  private func classifySymlink(name: String, bytes: [UInt8], kind: ContainerKind) -> Candidate? {
    if source == .repository {
      guard kind == .plugins || Self.isValidEntryName(name, kind: kind) else { return nil }
      return Candidate(name: name, nameBytes: bytes, prefailure: .symlinkRejected)
    }
    var target = stat()
    guard fstatat(fd, name, &target, 0) == 0 else {
      let failure = HarnessFileConfinement.mapErrno(errno, whenSymlink: true)
      return Candidate(name: name, nameBytes: bytes, prefailure: failure)
    }
    switch target.st_mode & S_IFMT {
    case S_IFDIR:
      return Candidate(name: name, nameBytes: bytes, prefailure: nil)
    case S_IFREG:
      return nil
    default:
      return Candidate(name: name, nameBytes: bytes, prefailure: .unsupportedFileType)
    }
  }

  private static func isValidEntryName(_ name: String, kind: ContainerKind) -> Bool {
    switch kind {
    case .plugins: HarnessIdentifier.isValidPluginName(name)
    case .standaloneSkills: HarnessIdentifier.isValidStandaloneSkillName(name)
    case .pluginSkills: HarnessIdentifier.isValidSegment(name)
    }
  }

  private static func insertBounded(
    _ candidate: Candidate, into candidates: inout [Candidate], hitLimit: inout Bool
  ) {
    if candidates.count >= HarnessFileConfinement.Limits.maxLayerCandidates {
      hitLimit = true
      guard let last = candidates.last,
        candidate.nameBytes.lexicographicallyPrecedes(last.nameBytes)
      else { return }
      candidates.removeLast()
    }
    var low = 0
    var high = candidates.count
    while low < high {
      let mid = (low + high) / 2
      if candidates[mid].nameBytes.lexicographicallyPrecedes(candidate.nameBytes) {
        low = mid + 1
      } else {
        high = mid
      }
    }
    candidates.insert(candidate, at: low)
  }

  private static func invalidUTF8EntryDiagnostic(_ bytes: [UInt8]) -> HarnessExtensionDiagnostic {
    let preview = bytes.prefix(24).map { byte -> String in
      if byte >= 0x20, byte <= 0x7E { return String(UnicodeScalar(byte)) }
      return String(format: "\\x%02x", byte)
    }.joined()
    let label = HarnessExtensionDiagnostic.safeLabel(preview)
    return .error(.invalidEntryName, "UTF-8 として解釈できないエントリ名「\(label)」をスキップしました。")
  }

  private static func isASCIILocalhost(_ host: String) -> Bool {
    let bytes = Array(host.utf8)
    guard bytes.count == localhostBytes.count else { return false }
    return zip(bytes, localhostBytes).allSatisfy { byte, expected in
      let lowered = (byte >= 0x41 && byte <= 0x5A) ? byte + 0x20 : byte
      return lowered == expected
    }
  }

  private static func hasValidEncodedPath(_ encoded: String) -> Bool {
    let bytes = Array(encoded.utf8)
    guard bytes.first == 0x2F, !bytes.contains(0x00) else { return false }
    var index = 0
    while index < bytes.count {
      guard bytes[index] == 0x25 else {
        index += 1
        continue
      }
      guard index + 2 < bytes.count, let hi = hexNibble(bytes[index + 1]),
        let lo = hexNibble(bytes[index + 2])
      else { return false }
      let decoded = (hi << 4) | lo
      guard decoded != 0x00, decoded != 0x2F else { return false }
      index += 3
    }
    return true
  }

  private static func hexNibble(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 0x30...0x39: byte - 0x30
    case 0x41...0x46: byte - 0x41 + 10
    case 0x61...0x66: byte - 0x61 + 10
    default: nil
    }
  }
}
