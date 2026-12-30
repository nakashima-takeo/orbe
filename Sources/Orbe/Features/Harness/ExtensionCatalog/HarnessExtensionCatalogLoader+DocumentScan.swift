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
    let isLinked: Bool
    let prefailure: HarnessFileConfinement.Failure?

    init(
      parentPath: [String], fileName: String, parentResolvedPath: String, fallbackName: String,
      isLinked: Bool = false, prefailure: HarnessFileConfinement.Failure? = nil
    ) {
      self.parentPath = parentPath
      self.fileName = fileName
      self.relativePath = (parentPath + [fileName]).joined(separator: "/")
      self.parentResolvedPath = parentResolvedPath
      self.fallbackName = fallbackName
      self.isLinked = isLinked
      self.prefailure = prefailure
    }
  }

  struct DocumentSection {
    let kind: DocumentKind
    let rootPath: String
    var documents: [LoadedDocument] = []
    var incomplete = false
    private(set) var diagnostics: HarnessExtensionLayerDiagnosticList

    init(kind: DocumentKind, package: Reader, plugin: String?) {
      self.kind = kind
      rootPath = package.childPath(kind.section.rawValue)
      diagnostics = .init(
        source: package.source, plugin: plugin, section: kind.section, rootPath: rootPath)
    }

    mutating func reportIncomplete(_ diagnostic: HarnessExtensionDiagnostic, at path: String) {
      incomplete = true
      report(diagnostic, at: path)
    }

    mutating func report(_ diagnostic: HarnessExtensionDiagnostic, at path: String) {
      diagnostics.append(diagnostic, at: path)
    }
  }

  private struct DocumentFolder {
    let reader: Reader
    let path: [String]
    let isRecursive: Bool
    var isLinked = false
  }

  struct DocumentScan {
    let package: Reader
    var section: DocumentSection
    private(set) var candidates: [DocumentCandidate] = []
    private(set) var hitLimit = false
    private var takenPaths: [[String]] = []
    private var reachedCount = 0
    private var rawCount = 0
    private var ancestors: Set<HarnessPOSIXFileID> = []

    init(kind: DocumentKind, package: Reader, plugin: String?) {
      self.package = package
      section = DocumentSection(kind: kind, package: package, plugin: plugin)
    }

    private var canList: Bool { rawCount <= HarnessFileConfinement.Limits.maxLayerRawEntries }

    mutating func takeCandidates() -> [DocumentCandidate] {
      defer { candidates = [] }
      takenPaths += candidates.map(\.parentPath)
      return candidates
    }

    mutating func scanTree(
      _ reader: Reader, path: [String], isDeclared: Bool, budget: inout Reader.LayerBudget
    ) {
      guard let packageID = Self.fileID(package), let treeID = Self.fileID(reader) else {
        report(.unreadable, at: reader.rootPath)
        return
      }
      ancestors = [packageID]
      if package.confinement == .strict { ancestors.remove(treeID) }
      let folder = DocumentFolder(reader: reader, path: path, isRecursive: true)
      if section.kind == .skill, isDeclared {
        scanDeclaredSkills(folder, budget: &budget)
      } else {
        scanDirectory(folder, budget: &budget)
      }
    }

    mutating func scanDeclared(
      _ reader: Reader, path: [String], fallbackName: String, budget: inout Reader.LayerBudget
    ) {
      ancestors = []
      let folder = DocumentFolder(reader: reader, path: path, isRecursive: false)
      switch section.kind {
      case .agent:
        scanDirectory(folder, budget: &budget)
      case .skill:
        if reader.hasOptionalChild(DocumentKind.skillFileName) {
          insertSkill(reader, path: path, fallbackName: fallbackName)
        } else {
          scanDeclaredSkills(folder, budget: &budget)
        }
      }
    }

    private mutating func scanDeclaredSkills(
      _ folder: DocumentFolder, budget: inout Reader.LayerBudget
    ) {
      let location = folder.reader.rootPath
      reportingMissingSkill(in: folder.path, at: location, budget: &budget) { scan, budget in
        scan.scanDirectory(folder, budget: &budget)
      }
    }

    mutating func insertSkill(
      _ reader: Reader, path: [String], fallbackName: String, isLinked: Bool = false
    ) {
      insert(
        DocumentCandidate(
          parentPath: path, fileName: DocumentKind.skillFileName,
          parentResolvedPath: reader.rootPath, fallbackName: fallbackName,
          isLinked: isLinked || reader.isLink(DocumentKind.skillFileName)))
    }

    mutating func insertDeclaredFile(_ path: [String]) {
      guard let fileName = path.last else { return }
      let parentPath = Array(path.dropLast())
      insert(
        DocumentCandidate(
          parentPath: parentPath, fileName: fileName,
          parentResolvedPath: package.childPath(parentPath.joined(separator: "/")),
          fallbackName: Self.stem(fileName)))
    }

    static func isMarkdown(_ name: String) -> Bool {
      name.utf8.count > 3 && name.utf8.suffix(3).elementsEqual(".md".utf8)
    }

    private static func stem(_ name: String) -> String {
      String(name.unicodeScalars.dropLast(3))
    }

    private static func fileID(_ reader: Reader) -> HarnessPOSIXFileID? {
      var info = stat()
      guard fstat(reader.fd, &info) == 0 else { return nil }
      return HarnessPOSIXFileID(info)
    }

    private mutating func scanDirectory(_ folder: DocumentFolder, budget: inout Reader.LayerBudget)
    {
      let reader = folder.reader
      guard let fileID = Self.fileID(reader) else {
        report(.unreadable, at: reader.rootPath)
        return
      }
      guard ancestors.insert(fileID).inserted else {
        reachedCount += 1
        if package.confinement == .followingLinks { report(.symlinkLoop, at: reader.rootPath) }
        return
      }
      defer { ancestors.remove(fileID) }
      do {
        for name in try entries(reader) {
          guard !budget.isExhausted else { break }
          classify(name, in: folder, budget: &budget)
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
        guard canList else {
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
      _ name: String, in folder: DocumentFolder, budget: inout Reader.LayerBudget
    ) {
      let reader = folder.reader
      let isDocument = section.kind == .agent && Self.isMarkdown(name)
      var info = stat()
      var failure: HarnessFileConfinement.Failure?
      if fstatat(reader.fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
        failure = HarnessFileConfinement.mapErrno(errno, whenSymlink: false)
      }
      let isLink = info.st_mode & S_IFMT == S_IFLNK
      if isLink, !isDocument, reader.confinement == .strict {
        enterLink(name, in: folder, budget: &budget)
        return
      }
      if isLink, reader.confinement == .followingLinks, fstatat(reader.fd, name, &info, 0) != 0 {
        failure = HarnessFileConfinement.mapErrno(errno, whenSymlink: true)
      }
      if failure == nil {
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
          enter(name, isLink: isLink, in: folder, budget: &budget)
          return
        case S_IFLNK, S_IFREG: break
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
          parentPath: folder.path, fileName: name, parentResolvedPath: reader.rootPath,
          fallbackName: Self.stem(name), isLinked: folder.isLinked || isLink, prefailure: failure))
    }

    private mutating func enter(
      _ name: String, isLink: Bool, in folder: DocumentFolder, budget: inout Reader.LayerBudget
    ) {
      guard section.kind == .skill || (folder.isRecursive && canList),
        let path = childPath(name, in: folder)
      else { return }
      do {
        try budget.consumeResolutionSteps(1)
      } catch { return }
      let location = folder.reader.childPath(name)
      let result = folder.reader.withSubdirectory(name) { child in
        let child = DocumentFolder(
          reader: child, path: path, isRecursive: folder.isRecursive,
          isLinked: folder.isLinked || isLink)
        visit(child, at: location, budget: &budget)
      }
      switch result {
      case .opened: break
      case .absent: report(.notFound, at: location)
      case .failed(let failure): report(failure, at: location)
      }
    }

    private mutating func enterLink(
      _ name: String, in folder: DocumentFolder, budget: inout Reader.LayerBudget
    ) {
      guard section.kind == .skill || canList, let path = childPath(name, in: folder) else {
        return
      }
      let location = folder.reader.childPath(name)
      do {
        _ = try package.withDirectory(path, budget: &budget) { target, budget in
          let target = DocumentFolder(
            reader: target, path: path, isRecursive: folder.isRecursive, isLinked: true)
          visit(target, at: location, budget: &budget)
        }
      } catch is HarnessFileConfinement.LayerBudgetExceeded {
        return
      } catch {
        report((error as? HarnessFileConfinement.Failure) ?? .unreadable, at: location)
      }
    }

    private mutating func childPath(_ name: String, in folder: DocumentFolder) -> [String]? {
      guard folder.path.count + 1 < HarnessFileConfinement.Limits.maxDirectoryStackDepth else {
        report(.symlinkLoop, at: folder.reader.childPath(name))
        return nil
      }
      return folder.path + [name]
    }

    private mutating func visit(
      _ folder: DocumentFolder, at location: String, budget: inout Reader.LayerBudget
    ) {
      switch section.kind {
      case .agent:
        if folder.isRecursive { scanDirectory(folder, budget: &budget) }
      case .skill where folder.isRecursive && folder.path.count == 2:
        reportingMissingSkill(in: folder.path, at: location, budget: &budget) { scan, budget in
          scan.visitSkillFolder(folder, budget: &budget)
        }
      case .skill:
        visitSkillFolder(folder, budget: &budget)
      }
    }

    private mutating func visitSkillFolder(
      _ folder: DocumentFolder, budget: inout Reader.LayerBudget
    ) {
      if folder.reader.hasOptionalChild(DocumentKind.skillFileName), let name = folder.path.last {
        insertSkill(
          folder.reader, path: folder.path, fallbackName: name, isLinked: folder.isLinked)
      } else if folder.isRecursive, canList {
        scanDirectory(folder, budget: &budget)
      }
    }

    private mutating func reportingMissingSkill(
      in path: [String], at location: String, budget: inout Reader.LayerBudget,
      _ search: (inout Self, inout Reader.LayerBudget) -> Void
    ) {
      let reached = reachedCount
      let reported = section.diagnostics.items.count
      search(&self, &budget)
      guard reachedCount == reached, section.diagnostics.items.count == reported, !hitLimit,
        !budget.isExhausted, !takenPaths.contains(where: { $0.starts(with: path) })
      else { return }
      section.report(.warning(.missingSkillFile, "SKILL.md が見つかりません。"), at: location)
    }

    private mutating func insert(_ candidate: DocumentCandidate) {
      reachedCount += 1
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
      if takenPaths.count + candidates.count > HarnessFileConfinement.Limits.maxLayerCandidates {
        hitLimit = true
        candidates.removeLast()
      }
    }

    private mutating func report(_ failure: HarnessFileConfinement.Failure, at path: String) {
      section.reportIncomplete(.fromConfinement(failure), at: path)
    }
  }
}
