import Foundation

extension HarnessExtensionCatalogLoader {
  private static let maxListedPaths = 8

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
    let isLinked: Bool
    let parsed: HarnessDefinitionDocument
    var shadowing: HarnessExtensionDiagnostic?

    var depth: Int { relativePath.utf8.count(where: { $0 == UInt8(ascii: "/") }) }

    static func invalid(
      _ candidate: DocumentCandidate, _ failure: HarnessFileConfinement.Failure
    ) -> Self {
      Self(
        filePath: Reader.joinedPath(candidate.parentResolvedPath, candidate.fileName),
        directoryPath: candidate.parentResolvedPath, relativePath: candidate.relativePath,
        fileID: nil, isLinked: candidate.isLinked,
        parsed: .invalid(localName: candidate.fallbackName, .fromConfinement(failure)))
    }
  }

  static func loadDocuments(
    _ kind: DocumentKind, places: [HarnessPackageLayout.DocumentPlace], from package: Reader,
    plugin: String?, budget: inout Reader.LayerBudget
  ) -> DocumentSection {
    var scan = DocumentScan(kind: kind, package: package, plugin: plugin)
    var read: [DocumentFile] = []
    var files: [DocumentFile] = []
    var isTruncated = false
    for place in places where mayHaveDocuments(at: place, in: package) {
      guard !budget.isExhausted else {
        isTruncated = true
        break
      }
      scanPlace(place, into: &scan, plugin: plugin, budget: &budget)
      let loaded = loadCandidates(
        scan.takeCandidates(), kind: kind, package: package, isPluginScoped: plugin != nil,
        budget: &budget)
      let added = withoutRepeats(loaded, after: read)
      read += added
      if kind == .skill, case .tree = place {
        files += withoutShadowedSkills(added)
      } else {
        files += added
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
    case .tree(let folder, let manifest):
      manifest != nil || package.hasOptionalChild(folder)
    case .declared:
      true
    case .rootSkill(let folder):
      !package.hasOptionalChild(folder) && package.hasOptionalChild(DocumentKind.skillFileName)
    }
  }

  private static func scanPlace(
    _ place: HarnessPackageLayout.DocumentPlace, into scan: inout DocumentScan, plugin: String?,
    budget: inout Reader.LayerBudget
  ) {
    let package = scan.package
    let rootName = plugin ?? (package.rootPath as NSString).lastPathComponent
    switch place {
    case .tree(let folder, let manifest):
      scanTree(folder, declaredIn: manifest, into: &scan, budget: &budget)
    case .rootSkill:
      scan.insertSkill(package, path: [], fallbackName: rootName)
    case .declared(let path, let manifest):
      let location = package.locationPath(path)
      if let diagnostic = unsupportedDeclaration(path, in: manifest) {
        scan.section.reportIncomplete(diagnostic, at: location)
        return
      }
      do {
        guard let target = try package.resolveDeclaredPath(path, budget: &budget) else {
          scan.section.reportIncomplete(missingDeclaration(path, in: manifest), at: location)
          return
        }
        try scanDeclared(target, rootName: rootName, into: &scan, budget: &budget)
      } catch is HarnessFileConfinement.LayerBudgetExceeded {
        return
      } catch {
        let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
        scan.section.reportIncomplete(.fromConfinement(failure), at: location)
      }
    }
  }

  private static func scanTree(
    _ folder: String, declaredIn manifest: String?, into scan: inout DocumentScan,
    budget: inout Reader.LayerBudget
  ) {
    let location = scan.package.childPath(folder)
    do {
      let target = try scan.package.withDirectory([folder], budget: &budget) { reader, budget in
        scan.scanTree(reader, path: [folder], isDeclared: manifest != nil, budget: &budget)
      }
      guard case .directory = target else { throw HarnessFileConfinement.Failure.notADirectory }
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return
    } catch HarnessFileConfinement.Failure.notFound {
      guard let manifest else { return }
      scan.section.reportIncomplete(missingDeclaration(folder, in: manifest), at: location)
    } catch {
      let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
      scan.section.reportIncomplete(.fromConfinement(failure), at: location)
    }
  }

  private static func scanDeclared(
    _ target: Reader.DeclaredTarget, rootName: String, into scan: inout DocumentScan,
    budget: inout Reader.LayerBudget
  ) throws {
    if target.isDirectory {
      _ = try scan.package.withDirectory(target.components, budget: &budget) { reader, budget in
        scan.scanDeclared(
          reader, path: target.components, fallbackName: target.components.last ?? rootName,
          budget: &budget)
      }
    } else if scan.section.kind == .skill {
      throw HarnessFileConfinement.Failure.notADirectory
    } else if target.components.last.map(DocumentScan.isMarkdown) == true {
      scan.insertDeclaredFile(target.components)
    } else {
      throw HarnessFileConfinement.Failure.unsupportedFileType
    }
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
        let folder = first.parentPath
        let target = try package.withDirectory(folder, budget: &budget) { parent, budget in
          for candidate in group where !budget.isExhausted {
            guard let read = readDocument(candidate, parent: parent, package: package, &budget)
            else { return }
            files.append(documentFile(candidate, read, kind: kind, isPluginScoped: isPluginScoped))
          }
        }
        guard case .directory = target else { throw HarnessFileConfinement.Failure.notADirectory }
      } catch is HarnessFileConfinement.LayerBudgetExceeded {
        break
      } catch {
        let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
        files += group.map { .invalid($0, $0.prefailure ?? failure) }
      }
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
      relativePath: candidate.relativePath, fileID: file.id, isLinked: candidate.isLinked,
      parsed: parsed)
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
      return file.map { .success($0) } ?? .failure(.notFound)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return nil
    } catch {
      return .failure((error as? HarnessFileConfinement.Failure) ?? .unreadable)
    }
  }

  private static func withoutRepeats(
    _ files: [DocumentFile], after earlier: [DocumentFile]
  ) -> [DocumentFile] {
    let earlierPaths = Set(earlier.map(\.relativePath))
    var sameFiles: [HarnessPOSIXFileID: [(file: DocumentFile, isEarlier: Bool)]] = [:]
    for file in earlier {
      if let fileID = file.fileID { sameFiles[fileID, default: []].append((file, true)) }
    }
    return files.sorted {
      if $0.depth != $1.depth { return $0.depth < $1.depth }
      if $0.isLinked != $1.isLinked { return !$0.isLinked }
      return $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8)
    }.filter { file in
      guard !earlierPaths.contains(file.relativePath) else { return false }
      guard let fileID = file.fileID else { return true }
      let isRepeat = sameFiles[fileID, default: []].contains { other, isEarlier in
        file.isLinked || other.isLinked
          ? file.parsed.localName == other.parsed.localName : isEarlier
      }
      if !isRepeat { sameFiles[fileID, default: []].append((file, false)) }
      return !isRepeat
    }
  }

  private static func withoutShadowedSkills(_ files: [DocumentFile]) -> [DocumentFile] {
    Dictionary(grouping: files) { $0.parsed.collisionKey }.flatMap { name, sameName in
      let depth = sameName.map(\.depth).min()
      let deeper = sameName.filter { $0.depth != depth }
      guard let name, !deeper.isEmpty, sameName.count - deeper.count == 1,
        var shallowest = sameName.first(where: { $0.depth == depth })
      else { return sameName }
      let label = HarnessExtensionDiagnostic.safeLabel(name)
      shallowest.shadowing = .note(
        .shadowedSkill(name),
        "より深い階層にある同名のスキル「\(label)」は読み込みません（\(pathList(deeper.map(\.relativePath)))）。")
      return [shallowest]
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
      if let shadowing = file.shadowing {
        HarnessExtensionDiagnostic.appendBounded(shadowing, into: &diagnostics)
      }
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
    let detail =
      "「\(HarnessExtensionDiagnostic.safeLabel(name))」が同一コンテナ内で衝突しています"
      + "（\(pathList(paths))）。"
    return switch kind {
    case .skill: .error(.skillNameCollision(name), "スキル名\(detail)")
    case .agent: .error(.agentNameCollision(name), "エージェント名\(detail)")
    }
  }

  private static func pathList(_ paths: [String]) -> String {
    var locations = paths.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
      .prefix(maxListedPaths).map(HarnessExtensionDiagnostic.safeLabel)
    let rest = paths.count - locations.count
    if rest > 0 { locations.append("ほか \(rest) 件") }
    return locations.joined(separator: "、")
  }
}
