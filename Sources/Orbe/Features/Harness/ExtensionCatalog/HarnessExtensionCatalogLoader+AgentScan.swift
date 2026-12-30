import Darwin
import Foundation

extension HarnessExtensionCatalogLoader {
  struct AgentFileCandidate {
    let parentSubdirs: [String]
    let fileName: String
    let relativePath: String
    let parentResolvedPath: String
    let isSymlink: Bool
    let prefailure: HarnessFileConfinement.Failure?

    var stem: String { String(fileName.unicodeScalars.dropLast(3)) }
  }

  struct AgentScan {
    private var rawCount = 0
    private var ancestors: Set<HarnessPOSIXFileID> = []
    private var hitLimit = false
    private(set) var candidates: [AgentFileCandidate] = []
    var section: AgentsSection

    init(section: AgentsSection) { self.section = section }

    mutating func scan(
      _ reader: HarnessExtensionPackageReader, package: HarnessExtensionPackageReader,
      budget: inout HarnessExtensionPackageReader.LayerBudget
    ) {
      if reader.confinement == .followingLinks {
        var root = stat()
        guard fstat(package.fd, &root) == 0 else {
          report(.unreadable, in: reader)
          return
        }
        ancestors.insert(HarnessPOSIXFileID(root))
      }
      scanDirectory(reader, path: [], budget: &budget)
      if hitLimit {
        section.report(
          .error(
            .entryLimitExceeded,
            "エントリ数が上限（走査 4,096 件／候補 512 件）を超えました。"),
          in: reader)
      }
    }

    private mutating func scanDirectory(
      _ reader: HarnessExtensionPackageReader, path: [String],
      budget: inout HarnessExtensionPackageReader.LayerBudget
    ) {
      var info = stat()
      guard fstat(reader.fd, &info) == 0 else {
        report(.unreadable, in: reader)
        return
      }
      let fileID = HarnessPOSIXFileID(info)
      guard ancestors.insert(fileID).inserted else {
        report(.symlinkLoop, in: reader)
        return
      }
      defer { ancestors.remove(fileID) }
      do {
        let names = try entries(reader)
        for name in names {
          guard !budget.isExhausted else { break }
          classify(name, in: reader, path: path, budget: &budget)
        }
      } catch {
        report((error as? HarnessFileConfinement.Failure) ?? .unreadable, in: reader)
      }
    }

    private mutating func entries(_ reader: HarnessExtensionPackageReader) throws -> [String] {
      let dir = try HarnessFileConfinement.duplicateAndOpenDir(reader.fd)
      defer { closedir(dir) }
      var names: [String] = []
      while let bytes = try HarnessFileConfinement.nextDirectoryEntryBytes(dir) {
        if HarnessPOSIXConfinement.isDotOrDotDot(bytes) { continue }
        rawCount += 1
        guard rawCount <= HarnessFileConfinement.Limits.maxLayerRawEntries else {
          hitLimit = true
          break
        }
        if bytes.first == UInt8(ascii: ".") { continue }
        guard !bytes.contains(0), let name = String(validating: bytes, as: UTF8.self) else {
          section.report(
            HarnessExtensionPackageReader.invalidUTF8EntryDiagnostic(bytes), in: reader)
          continue
        }
        names.append(name)
      }
      return names.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    private mutating func classify(
      _ name: String, in reader: HarnessExtensionPackageReader, path: [String],
      budget: inout HarnessExtensionPackageReader.LayerBudget
    ) {
      let isMarkdown = name.utf8.count > 3 && name.utf8.suffix(3).elementsEqual(".md".utf8)
      var info = stat()
      var failure: HarnessFileConfinement.Failure?
      if fstatat(reader.fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
        failure = HarnessFileConfinement.mapErrno(errno, whenSymlink: false)
      }
      let isLink = info.st_mode & S_IFMT == S_IFLNK
      if isLink, reader.confinement == .followingLinks, fstatat(reader.fd, name, &info, 0) != 0 {
        failure = HarnessFileConfinement.mapErrno(errno, whenSymlink: true)
      }
      if failure == nil {
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
          descend(name, in: reader, path: path, budget: &budget)
          return
        case S_IFLNK:
          if !isMarkdown { failure = .symlinkRejected }
        case S_IFREG: break
        default: failure = .unsupportedFileType
        }
      }
      guard isMarkdown else {
        if let failure, isLink || failure != .unsupportedFileType {
          report(failure, in: reader, name: name)
        }
        return
      }
      insert(
        AgentFileCandidate(
          parentSubdirs: path, fileName: name,
          relativePath: (["agents"] + path + [name]).joined(separator: "/"),
          parentResolvedPath: reader.rootPath, isSymlink: isLink, prefailure: failure))
    }

    private mutating func descend(
      _ name: String, in reader: HarnessExtensionPackageReader, path: [String],
      budget: inout HarnessExtensionPackageReader.LayerBudget
    ) {
      guard rawCount <= HarnessFileConfinement.Limits.maxLayerRawEntries else { return }
      guard path.count + 2 < HarnessFileConfinement.Limits.maxDirectoryStackDepth else {
        report(.symlinkLoop, in: reader, name: name)
        return
      }
      do {
        try budget.consumeResolutionSteps(1)
      } catch { return }
      let result = reader.withSubdirectory(name) {
        scanDirectory($0, path: path + [name], budget: &budget)
      }
      switch result {
      case .opened: break
      case .absent: report(.notFound, in: reader, name: name)
      case .failed(let failure): report(failure, in: reader, name: name)
      }
    }

    private mutating func insert(_ candidate: AgentFileCandidate) {
      var low = 0
      var high = candidates.count
      while low < high {
        let mid = (low + high) / 2
        if candidates[mid].relativePath.utf8.lexicographicallyPrecedes(candidate.relativePath.utf8)
        {
          low = mid + 1
        } else {
          high = mid
        }
      }
      candidates.insert(candidate, at: low)
      if candidates.count > HarnessFileConfinement.Limits.maxLayerCandidates {
        hitLimit = true
        candidates.removeLast()
      }
    }

    private mutating func report(
      _ failure: HarnessFileConfinement.Failure, in reader: HarnessExtensionPackageReader,
      name: String? = nil
    ) {
      section.report(.fromConfinement(failure), in: reader, name: name)
    }
  }
}
