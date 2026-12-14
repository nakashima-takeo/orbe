import Darwin
import Foundation

extension HarnessCatalogLoader {
  private static let localhostBytes = Array("localhost".utf8)

  /// ローカル `file://` URL を検証し、末尾 `/`（`"/"` 除く）を除いた正準 UTF-8 パスを返す。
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
    guard hasValidEncodedUserRootPath(absolute.path(percentEncoded: true)) else { return nil }
    let decodedBytes = Array(absolute.path(percentEncoded: false).utf8)
    guard decodedBytes.first == 0x2F, !decodedBytes.contains(0x00) else { return nil }
    var end = decodedBytes.count
    while end > 1, decodedBytes[end - 1] == 0x2F {
      end -= 1
    }
    return String(validating: decodedBytes[..<end], as: UTF8.self)
  }

  private static func isASCIILocalhost(_ host: String) -> Bool {
    let bytes = Array(host.utf8)
    guard bytes.count == localhostBytes.count else { return false }
    for index in bytes.indices {
      let byte = bytes[index]
      let lowered = (byte >= 0x41 && byte <= 0x5A) ? byte + 0x20 : byte
      if lowered != localhostBytes[index] { return false }
    }
    return true
  }

  private static func hasValidEncodedUserRootPath(_ encoded: String) -> Bool {
    let bytes = Array(encoded.utf8)
    guard bytes.first == 0x2F, !bytes.contains(0x00) else { return false }
    var index = 0
    while index < bytes.count {
      if bytes[index] == 0x25 {
        guard index + 2 < bytes.count,
          let hi = hexNibble(bytes[index + 1]),
          let lo = hexNibble(bytes[index + 2])
        else { return false }
        let decoded = (hi << 4) | lo
        guard decoded != 0x00, decoded != 0x2F else { return false }
        index += 3
      } else {
        index += 1
      }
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

  static func failedLayer(
    source: HarnessRoleSource, path: String, failure: HarnessFileConfinement.Failure
  ) -> LayerLoadResult {
    LayerLoadResult(
      skillsIncomplete: true,
      rolesIncomplete: true,
      skillsContentIncomplete: true,
      rolesContentIncomplete: true,
      diagnostics: [
        HarnessCatalogLayerDiagnostic(
          source: source, kind: .root, path: path, diagnostic: .fromConfinement(failure))
      ]
    )
  }

  /// 生エントリ上限（4,096 件）で即打ち切り、候補は生 UTF-8 バイト列辞書順で先頭 512 件のみ保持する。
  static func scanContainer(
    dirFd: Int32, containerPath: String, source: HarnessRoleSource, kind: HarnessCatalogLayerKind
  ) -> ContainerScanResult {
    let dir: UnsafeMutablePointer<DIR>
    do {
      dir = try HarnessFileConfinement.duplicateAndOpenDir(dirFd)
    } catch {
      return ContainerScanResult(
        candidates: [],
        incomplete: true,
        diagnostics: [
          confinementLayerDiagnostic(
            error: error, source: source, kind: kind, path: containerPath)
        ])
    }
    defer { closedir(dir) }

    var rawCount = 0
    var candidates: [ScannedCandidate] = []
    var incomplete = false
    var hitLimit = false
    var diagnostics: [HarnessCatalogLayerDiagnostic] = []

    do {
      while let nameBytes = try HarnessFileConfinement.nextDirectoryEntryBytes(dir) {
        if HarnessPOSIXConfinement.isDotOrDotDot(nameBytes) { continue }
        rawCount += 1
        if rawCount > HarnessFileConfinement.Limits.maxLayerRawEntries {
          hitLimit = true
          break
        }
        guard !nameBytes.contains(0), let name = String(validating: nameBytes, as: UTF8.self)
        else {
          diagnostics.append(
            invalidUTF8EntryDiagnostic(
              bytes: nameBytes, containerPath: containerPath, source: source, kind: kind))
          continue
        }
        if let candidate = classifyCandidate(
          dirFd: dirFd, name: name, nameBytes: nameBytes, source: source, kind: kind)
        {
          insertBoundedCandidate(candidate, into: &candidates, hitLimit: &hitLimit)
        }
      }
    } catch {
      incomplete = true
      diagnostics.append(
        confinementLayerDiagnostic(error: error, source: source, kind: kind, path: containerPath))
    }

    if hitLimit {
      incomplete = true
      diagnostics.append(
        HarnessCatalogLayerDiagnostic(
          source: source, kind: kind, path: containerPath,
          diagnostic: .error(
            .entryLimitExceeded,
            "エントリ数が上限（走査 4,096 件／候補 512 件）を超えたため走査を打ち切りました。")))
    }
    return ContainerScanResult(
      candidates: candidates, incomplete: incomplete, diagnostics: diagnostics)
  }

  private static func confinementLayerDiagnostic(
    error: Error, source: HarnessRoleSource, kind: HarnessCatalogLayerKind, path: String
  ) -> HarnessCatalogLayerDiagnostic {
    let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
    return HarnessCatalogLayerDiagnostic(
      source: source, kind: kind, path: path, diagnostic: .fromConfinement(failure))
  }

  private static func invalidUTF8EntryDiagnostic(
    bytes: [UInt8], containerPath: String, source: HarnessRoleSource, kind: HarnessCatalogLayerKind
  ) -> HarnessCatalogLayerDiagnostic {
    let hexPreview = bytes.prefix(24).map { byte -> String in
      if byte >= 0x20, byte <= 0x7E {
        return String(UnicodeScalar(byte))
      }
      return String(format: "\\x%02x", byte)
    }.joined()
    let label = HarnessCatalogDiagnostic.safeLabel(hexPreview)
    return HarnessCatalogLayerDiagnostic(
      source: source,
      kind: kind,
      path: containerPath,
      diagnostic: .error(
        .invalidEntryName, "UTF-8 として解釈できないエントリ名「\(label)」をスキップしました。"))
  }

  private static func classifyCandidate(
    dirFd: Int32, name: String, nameBytes: [UInt8],
    source: HarnessRoleSource, kind: HarnessCatalogLayerKind
  ) -> ScannedCandidate? {
    if nameBytes.first == UInt8(ascii: ".") { return nil }
    switch kind {
    case .roles:
      guard name.hasSuffix(".md") else { return nil }
      return ScannedCandidate(name: name, nameBytes: nameBytes, prefailure: nil)
    case .skills:
      return classifySkillCandidate(dirFd: dirFd, name: name, nameBytes: nameBytes, source: source)
    case .root:
      return nil
    }
  }

  private static func classifySkillCandidate(
    dirFd: Int32, name: String, nameBytes: [UInt8], source: HarnessRoleSource
  ) -> ScannedCandidate? {
    var lst = stat()
    guard fstatat(dirFd, name, &lst, AT_SYMLINK_NOFOLLOW) == 0 else {
      if errno == ENOENT { return nil }
      return ScannedCandidate(
        name: name, nameBytes: nameBytes,
        prefailure: HarnessFileConfinement.mapErrno(errno, whenSymlink: false))
    }
    switch lst.st_mode & S_IFMT {
    case S_IFREG:
      if source == .repository, HarnessCatalogIdentifier.isValidSkillName(name) {
        return ScannedCandidate(name: name, nameBytes: nameBytes, prefailure: .notADirectory)
      }
      return nil
    case S_IFDIR:
      return ScannedCandidate(name: name, nameBytes: nameBytes, prefailure: nil)
    case S_IFLNK:
      return classifySkillSymlink(dirFd: dirFd, name: name, nameBytes: nameBytes, source: source)
    default:
      return ScannedCandidate(name: name, nameBytes: nameBytes, prefailure: .unsupportedFileType)
    }
  }

  private static func classifySkillSymlink(
    dirFd: Int32, name: String, nameBytes: [UInt8], source: HarnessRoleSource
  ) -> ScannedCandidate? {
    if source == .repository {
      return ScannedCandidate(name: name, nameBytes: nameBytes, prefailure: .symlinkRejected)
    }
    var targetStat = stat()
    guard fstatat(dirFd, name, &targetStat, 0) == 0 else {
      return ScannedCandidate(
        name: name, nameBytes: nameBytes,
        prefailure: HarnessFileConfinement.mapErrno(errno, whenSymlink: true))
    }
    switch targetStat.st_mode & S_IFMT {
    case S_IFREG: return nil
    case S_IFDIR: return ScannedCandidate(name: name, nameBytes: nameBytes, prefailure: nil)
    default:
      return ScannedCandidate(name: name, nameBytes: nameBytes, prefailure: .unsupportedFileType)
    }
  }

  private static func insertBoundedCandidate(
    _ candidate: ScannedCandidate,
    into candidates: inout [ScannedCandidate],
    hitLimit: inout Bool
  ) {
    let cap = HarnessFileConfinement.Limits.maxLayerCandidates
    if candidates.count >= cap {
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
}
