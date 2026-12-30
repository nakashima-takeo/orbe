import Foundation

extension HarnessExtensionCatalogLoader {
  private static let maxCollisionPaths = 8

  struct LoadedDocument {
    let name: HarnessIdentifier.QualifiedName
    let filePath: String
    let directoryPath: String
    let relativePath: String
    let description: String?
    let body: String?
    let validity: HarnessExtensionValidity
    let diagnostics: [HarnessExtensionDiagnostic]
  }

  private struct DocumentFile {
    let filePath: String
    let directoryPath: String
    let relativePath: String
    let fileID: HarnessPOSIXFileID?
    let parsed: HarnessDefinitionDocument

    static func invalid(
      _ candidate: DocumentCandidate, _ failure: HarnessFileConfinement.Failure
    ) -> Self {
      Self(
        filePath: Reader.joinedPath(candidate.parentResolvedPath, candidate.fileName),
        directoryPath: candidate.parentResolvedPath, relativePath: candidate.relativePath,
        fileID: nil,
        parsed: .invalid(localName: candidate.fallbackName, .fromConfinement(failure)))
    }
  }

  static func loadDocuments(
    _ kind: DocumentKind, places: [HarnessPackageLayout.DocumentPlace], from package: Reader,
    plugin: String?, budget: inout Reader.LayerBudget
  ) -> DocumentSection {
    var scan = DocumentScan(section: DocumentSection(kind: kind, package: package, plugin: plugin))
    var files: [DocumentFile] = []
    var isTruncated = false
    for place in places where mayHaveDocuments(at: place, in: package) {
      guard !budget.isExhausted else {
        isTruncated = true
        break
      }
      scanPlace(place, in: package, into: &scan, budget: &budget)
      let loaded = loadCandidates(
        scan.takeCandidates(), kind: kind, package: package, isPluginScoped: plugin != nil,
        budget: &budget)
      let knownIDs = Set(files.compactMap(\.fileID))
      let knownPaths = Set(files.map(\.relativePath))
      files += loaded.filter { file in
        !knownPaths.contains(file.relativePath)
          && file.fileID.map(knownIDs.contains) != true
      }
      isTruncated = budget.isExhausted
    }
    if scan.hitLimit {
      scan.section.reportIncomplete(
        .error(
          .entryLimitExceeded, "エントリ数が上限（走査 4,096 件／候補 512 件）を超えました。"),
        at: scan.section.rootPath)
    }
    if isTruncated {
      scan.section.reportIncomplete(.layerReadLimitExceeded(), at: scan.section.rootPath)
    }
    scan.section.documents = resolveCollisions(files, kind: kind, plugin: plugin)
    return scan.section
  }

  private static func mayHaveDocuments(
    at place: HarnessPackageLayout.DocumentPlace, in package: Reader
  ) -> Bool {
    switch place {
    case .tree(let folder, let isDeclared):
      isDeclared || package.hasOptionalChild(folder)
    case .declared:
      true
    case .rootSkill(let folder):
      !package.hasOptionalChild(folder) && package.hasOptionalChild(DocumentKind.skillFileName)
    }
  }

  private static func scanPlace(
    _ place: HarnessPackageLayout.DocumentPlace, in package: Reader, into scan: inout DocumentScan,
    budget: inout Reader.LayerBudget
  ) {
    let rootName = scan.section.plugin ?? (package.rootPath as NSString).lastPathComponent
    switch place {
    case .tree(let folder, let isDeclared):
      let outcome = package.withSubdirectory(folder) {
        scan.scanTree($0, path: [folder], package: package, budget: &budget)
      }
      switch outcome {
      case .absent where isDeclared:
        scan.section.reportIncomplete(missingDeclaration(folder), at: package.childPath(folder))
      case .opened, .absent: break
      case .failed(let failure):
        scan.section.reportIncomplete(.fromConfinement(failure), at: package.childPath(folder))
      }
    case .rootSkill:
      scan.insertSkill(package, path: [], fallbackName: rootName)
    case .declared(let path):
      scanDeclared(path, rootName: rootName, in: package, into: &scan, budget: &budget)
    }
  }

  private static func scanDeclared(
    _ path: String, rootName: String, in package: Reader, into scan: inout DocumentScan,
    budget: inout Reader.LayerBudget
  ) {
    let location = package.locationPath(path)
    if let diagnostic = unsupportedDeclaration(path) {
      scan.section.reportIncomplete(diagnostic, at: location)
      return
    }
    do {
      guard let target = try package.resolveDeclaredPath(path, budget: &budget) else {
        scan.section.reportIncomplete(missingDeclaration(path), at: location)
        return
      }
      if target.isDirectory {
        let failure = withDirectory(target.components[...], in: package) {
          scan.scanDeclared(
            $0, path: target.components, fallbackName: target.components.last ?? rootName,
            budget: &budget)
        }
        if let failure { throw failure }
      } else if scan.section.kind == .skill {
        throw HarnessFileConfinement.Failure.notADirectory
      } else if target.components.last.map(DocumentScan.isMarkdown) == true {
        scan.insertDeclaredFile(target.components, package: package)
      } else {
        throw HarnessFileConfinement.Failure.unsupportedFileType
      }
    } catch let failure as HarnessFileConfinement.Failure {
      scan.section.reportIncomplete(.fromConfinement(failure), at: location)
    } catch {}
  }

  private static func loadCandidates(
    _ candidates: [DocumentCandidate], kind: DocumentKind, package: Reader, isPluginScoped: Bool,
    budget: inout Reader.LayerBudget
  ) -> [DocumentFile] {
    // パスの正規化で異なるディレクトリを同一視しない。
    let groups = Dictionary(grouping: candidates) {
      Array($0.parentPath.joined(separator: "/").utf8)
    }
    var files: [DocumentFile] = []
    for key in groups.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
      guard let group = groups[key], let first = group.first else { continue }
      do {
        try budget.consumeResolutionSteps(first.parentPath.count)
      } catch { break }
      let failure = withDirectory(first.parentPath[...], in: package) { parent in
        for candidate in group where !budget.isExhausted {
          guard let file = readDocument(candidate, parent: parent, package: package, &budget)
          else { return }
          files.append(
            documentFile(candidate, file, kind: kind, isPluginScoped: isPluginScoped))
        }
      }
      if let failure { files += group.map { .invalid($0, $0.prefailure ?? failure) } }
      if budget.isExhausted { break }
    }
    return files
  }

  private static func documentFile(
    _ candidate: DocumentCandidate, _ read: Result<Reader.File, HarnessFileConfinement.Failure>,
    kind: DocumentKind, isPluginScoped: Bool
  ) -> DocumentFile {
    let file: Reader.File
    switch read {
    case .failure(let failure): return .invalid(candidate, failure)
    case .success(let value): file = value
    }
    let parsed =
      switch kind {
      case .agent:
        HarnessAgentDocumentParser.parse(
          data: file.data, fallbackLocalName: candidate.fallbackName)
      case .skill:
        HarnessSkillDocumentParser.parse(
          data: file.data, fallbackLocalName: candidate.fallbackName,
          isPluginScoped: isPluginScoped)
      }
    return DocumentFile(
      filePath: file.path, directoryPath: candidate.parentResolvedPath,
      relativePath: candidate.relativePath, fileID: file.id, parsed: parsed)
  }

  private static func readDocument(
    _ candidate: DocumentCandidate, parent: Reader, package: Reader,
    _ budget: inout Reader.LayerBudget
  ) -> Result<Reader.File, HarnessFileConfinement.Failure>? {
    if let failure = candidate.prefailure { return .failure(failure) }
    do {
      let file: Reader.File?
      do {
        file = try parent.readOptionalDirectFile(candidate.fileName, budget: &budget)
      } catch HarnessFileConfinement.Failure.symlinkRejected {
        file = try package.readOptionalFile(candidate.relativePath, budget: &budget)
      }
      return file.map(Result.success) ?? .failure(.notFound)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return nil
    } catch {
      return .failure((error as? HarnessFileConfinement.Failure) ?? .unreadable)
    }
  }

  private static func withDirectory(
    _ path: ArraySlice<String>, in reader: Reader, _ body: (Reader) -> Void
  ) -> HarnessFileConfinement.Failure? {
    guard let name = path.first else {
      body(reader)
      return nil
    }
    switch reader.withSubdirectory(name, { withDirectory(path.dropFirst(), in: $0, body) }) {
    case .opened(let failure): return failure
    case .absent: return .notFound
    case .failed(let failure): return failure
    }
  }

  private static func resolveCollisions(
    _ files: [DocumentFile], kind: DocumentKind, plugin: String?
  ) -> [LoadedDocument] {
    var paths: [String: [String]] = [:]
    for file in files {
      if let key = file.parsed.collisionKey { paths[key, default: []].append(file.relativePath) }
    }
    let collisions = Dictionary(
      uniqueKeysWithValues: paths.filter { $0.value.count > 1 }.map {
        ($0.key, collisionDiagnostic($0.key, paths: $0.value, kind: kind))
      })
    return files.map { file in
      let parsed = file.parsed
      var diagnostics = parsed.diagnostics
      if let collision = parsed.collisionKey.flatMap({ collisions[$0] }) {
        HarnessExtensionDiagnostic.appendBounded(collision, into: &diagnostics)
      }
      let isValid = parsed.description != nil && !diagnostics.contains { $0.severity == .error }
      return LoadedDocument(
        name: .init(plugin: plugin, localName: parsed.localName), filePath: file.filePath,
        directoryPath: file.directoryPath, relativePath: file.relativePath,
        description: isValid ? parsed.description : nil, body: isValid ? parsed.body : nil,
        validity: isValid ? .valid : .invalid, diagnostics: diagnostics)
    }.sorted {
      if !$0.name.rawValue.utf8.elementsEqual($1.name.rawValue.utf8) { return $0.name < $1.name }
      return $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8)
    }
  }

  private static func collisionDiagnostic(
    _ name: String, paths: [String], kind: DocumentKind
  ) -> HarnessExtensionDiagnostic {
    var locations = paths.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
      .prefix(maxCollisionPaths).map(HarnessExtensionDiagnostic.safeLabel)
    let rest = paths.count - locations.count
    if rest > 0 { locations.append("ほか \(rest) 件") }
    let detail =
      "「\(HarnessExtensionDiagnostic.safeLabel(name))」が同一コンテナ内で衝突しています"
      + "（\(locations.joined(separator: "、"))）。"
    return switch kind {
    case .skill: .error(.skillNameCollision(name), "スキル名\(detail)")
    case .agent: .error(.agentNameCollision(name), "エージェント名\(detail)")
    }
  }
}
