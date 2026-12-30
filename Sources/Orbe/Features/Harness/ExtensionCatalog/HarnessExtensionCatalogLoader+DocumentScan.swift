import Darwin
import Foundation

extension HarnessExtensionCatalogLoader {
  typealias Reader = HarnessExtensionPackageReader

  enum DocumentKind: Equatable {
    case skill
    case agent

    static let skillFileName = "SKILL.md"

    var section: HarnessExtensionSection {
      switch self {
      case .skill: .skills
      case .agent: .agents
      }
    }
  }

  struct DocumentCandidate {
    let parentPath: [String]
    let fileName: String
    let relativePath: String
    let parentResolvedPath: String
    let fallbackName: String
    let prefailure: HarnessFileConfinement.Failure?

    init(
      parentPath: [String], fileName: String, parentResolvedPath: String, fallbackName: String,
      prefailure: HarnessFileConfinement.Failure? = nil
    ) {
      self.parentPath = parentPath
      self.fileName = fileName
      self.relativePath = (parentPath + [fileName]).joined(separator: "/")
      self.parentResolvedPath = parentResolvedPath
      self.fallbackName = fallbackName
      self.prefailure = prefailure
    }
  }

  struct DocumentSection {
    let kind: DocumentKind
    let source: HarnessExtensionSource
    let plugin: String?
    let rootPath: String
    var documents: [LoadedDocument] = []
    var incomplete = false
    private(set) var diagnostics: [HarnessExtensionLayerDiagnostic] = []

    init(kind: DocumentKind, package: Reader, plugin: String?) {
      self.kind = kind
      self.source = package.source
      self.plugin = plugin
      self.rootPath = package.childPath(kind.section.rawValue)
    }

    mutating func reportIncomplete(_ diagnostic: HarnessExtensionDiagnostic, at path: String) {
      incomplete = true
      report(diagnostic, at: path)
    }

    mutating func report(_ diagnostic: HarnessExtensionDiagnostic, at path: String) {
      let limit = HarnessFileConfinement.Limits.maxEntryDiagnostics
      if diagnostics.count < limit {
        diagnostics.append(layerDiagnostic(diagnostic, at: path))
      } else if diagnostics[limit - 1].diagnostic.code != .diagnosticLimitExceeded {
        diagnostics[limit - 1] = layerDiagnostic(.diagnosticLimitExceeded(), at: rootPath)
      }
    }

    private func layerDiagnostic(
      _ diagnostic: HarnessExtensionDiagnostic, at path: String
    ) -> HarnessExtensionLayerDiagnostic {
      .init(
        source: source, plugin: plugin, section: kind.section, path: path, diagnostic: diagnostic)
    }
  }

  struct DocumentScan {
    var section: DocumentSection
    private(set) var candidates: [DocumentCandidate] = []
    private(set) var hitLimit = false
    private var takenCount = 0
    private var foundCount = 0
    private var rawCount = 0
    private var ancestors: Set<HarnessPOSIXFileID> = []

    init(section: DocumentSection) { self.section = section }

    mutating func takeCandidates() -> [DocumentCandidate] {
      defer { candidates = [] }
      takenCount += candidates.count
      return candidates
    }

    mutating func scanTree(
      _ reader: Reader, path: [String], package: Reader, budget: inout Reader.LayerBudget
    ) {
      if package.confinement == .followingLinks {
        var root = stat()
        guard fstat(package.fd, &root) == 0 else {
          report(.unreadable, at: reader.rootPath)
          return
        }
        ancestors = [HarnessPOSIXFileID(root)]
      }
      scanDirectory(reader, path: path, isRecursive: true, budget: &budget)
    }

    mutating func scanDeclared(
      _ reader: Reader, path: [String], fallbackName: String, budget: inout Reader.LayerBudget
    ) {
      ancestors = []
      switch section.kind {
      case .agent:
        scanDirectory(reader, path: path, isRecursive: false, budget: &budget)
      case .skill:
        if reader.hasOptionalChild(DocumentKind.skillFileName) {
          insertSkill(reader, path: path, fallbackName: fallbackName)
          return
        }
        reportingMissingSkill(at: reader.rootPath, budget: &budget) { scan, budget in
          scan.scanDirectory(reader, path: path, isRecursive: false, budget: &budget)
        }
      }
    }

    mutating func insertSkill(_ reader: Reader, path: [String], fallbackName: String) {
      insert(
        DocumentCandidate(
          parentPath: path, fileName: DocumentKind.skillFileName,
          parentResolvedPath: reader.rootPath, fallbackName: fallbackName))
    }

    mutating func insertDeclaredFile(_ path: [String], package: Reader) {
      guard let fileName = path.last else { return }
      let parentPath = Array(path.dropLast())
      insert(
        DocumentCandidate(
          parentPath: parentPath, fileName: fileName,
          parentResolvedPath: parentPath.reduce(package.rootPath, Reader.joinedPath),
          fallbackName: Self.stem(fileName)))
    }

    static func isMarkdown(_ name: String) -> Bool {
      name.utf8.count > 3 && name.utf8.suffix(3).elementsEqual(".md".utf8)
    }

    private static func stem(_ name: String) -> String {
      String(name.unicodeScalars.dropLast(3))
    }

    private mutating func scanDirectory(
      _ reader: Reader, path: [String], isRecursive: Bool, budget: inout Reader.LayerBudget
    ) {
      var info = stat()
      guard fstat(reader.fd, &info) == 0 else {
        report(.unreadable, at: reader.rootPath)
        return
      }
      let fileID = HarnessPOSIXFileID(info)
      guard ancestors.insert(fileID).inserted else {
        report(.symlinkLoop, at: reader.rootPath)
        return
      }
      defer { ancestors.remove(fileID) }
      do {
        for name in try entries(reader) {
          guard !budget.isExhausted else { break }
          classify(name, in: reader, path: path, isRecursive: isRecursive, budget: &budget)
        }
      } catch {
        report((error as? HarnessFileConfinement.Failure) ?? .unreadable, at: reader.rootPath)
      }
    }

    private mutating func entries(_ reader: Reader) throws -> [String] {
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
          section.reportIncomplete(
            Reader.invalidUTF8EntryDiagnostic(bytes), at: reader.rootPath)
          continue
        }
        names.append(name)
      }
      return names.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    private mutating func classify(
      _ name: String, in reader: Reader, path: [String], isRecursive: Bool,
      budget: inout Reader.LayerBudget
    ) {
      let isDocument = section.kind == .agent && Self.isMarkdown(name)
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
          visit(name, in: reader, path: path, isRecursive: isRecursive, budget: &budget)
          return
        case S_IFLNK:
          if !isDocument { failure = .symlinkRejected }
        case S_IFREG: break
        default: failure = .unsupportedFileType
        }
      }
      guard isDocument else {
        if let failure, isLink || failure != .unsupportedFileType {
          report(failure, at: reader.childPath(name))
        }
        return
      }
      insert(
        DocumentCandidate(
          parentPath: path, fileName: name, parentResolvedPath: reader.rootPath,
          fallbackName: Self.stem(name), prefailure: failure))
    }

    private mutating func visit(
      _ name: String, in reader: Reader, path: [String], isRecursive: Bool,
      budget: inout Reader.LayerBudget
    ) {
      switch section.kind {
      case .agent:
        guard isRecursive else { return }
        enter(name, in: reader, path: path, isRecursive: true, budget: &budget)
      case .skill where isRecursive && path.count == 1:
        reportingMissingSkill(at: reader.childPath(name), budget: &budget) { scan, budget in
          scan.enter(name, in: reader, path: path, isRecursive: true, budget: &budget)
        }
      case .skill:
        enter(name, in: reader, path: path, isRecursive: isRecursive, budget: &budget)
      }
    }

    private mutating func enter(
      _ name: String, in reader: Reader, path: [String], isRecursive: Bool,
      budget: inout Reader.LayerBudget
    ) {
      guard rawCount <= HarnessFileConfinement.Limits.maxLayerRawEntries else { return }
      guard path.count + 1 < HarnessFileConfinement.Limits.maxDirectoryStackDepth else {
        report(.symlinkLoop, at: reader.childPath(name))
        return
      }
      do {
        try budget.consumeResolutionSteps(1)
      } catch { return }
      let result = reader.withSubdirectory(name) { child in
        if section.kind == .skill, child.hasOptionalChild(DocumentKind.skillFileName) {
          insertSkill(child, path: path + [name], fallbackName: name)
        } else if isRecursive {
          scanDirectory(child, path: path + [name], isRecursive: true, budget: &budget)
        }
      }
      switch result {
      case .opened: break
      case .absent: report(.notFound, at: reader.childPath(name))
      case .failed(let failure): report(failure, at: reader.childPath(name))
      }
    }

    private mutating func reportingMissingSkill(
      at path: String, budget: inout Reader.LayerBudget,
      _ search: (inout Self, inout Reader.LayerBudget) -> Void
    ) {
      let found = foundCount
      let reported = section.diagnostics.count
      search(&self, &budget)
      guard foundCount == found, section.diagnostics.count == reported, !hitLimit,
        !budget.isExhausted
      else { return }
      section.report(.warning(.missingSkillFile, "SKILL.md が見つかりません。"), at: path)
    }

    private mutating func insert(_ candidate: DocumentCandidate) {
      foundCount += 1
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
      if takenCount + candidates.count > HarnessFileConfinement.Limits.maxLayerCandidates {
        hitLimit = true
        candidates.removeLast()
      }
    }

    private mutating func report(_ failure: HarnessFileConfinement.Failure, at path: String) {
      section.reportIncomplete(.fromConfinement(failure), at: path)
    }
  }
}
