import Foundation

extension HarnessConfigStore {
  func setInstruction(
    _ content: String,
    scope: HarnessInstructionScope,
    at: Date = Date()
  ) throws {
    let database = try requireDatabase()
    guard content.utf8.count <= HarnessInstructionText.maxBytes else {
      throw HarnessConfigStoreError.instructionTooLarge(maxBytes: HarnessInstructionText.maxBytes)
    }
    guard !content.utf8.contains(0x00) else {
      throw HarnessConfigStoreError.invalidInstructionContent("NUL バイトは使用できません。")
    }
    if HarnessInstructionText.trimUnicodeWhitespace(content).isEmpty {
      _ = try deleteInstruction(in: database, scope: scope)
      return
    }
    let storedAt = HarnessConfigPersistence.storedInstant(at)
    do {
      try database.transaction {
        switch scope {
        case .global:
          try database.upsertGlobalInstruction(content, updatedAt: storedAt)
        case .repository(let commonDir):
          try database.upsertRepositoryInstruction(
            content, commonDir: commonDir, updatedAt: storedAt)
        case .workspace(let workspaceId):
          try database.upsertWorkspaceInstruction(
            content, workspaceId: workspaceId, updatedAt: storedAt)
        }
      }
      storeInstructionInCache(content, scope: scope)
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  @discardableResult
  func removeInstruction(scope: HarnessInstructionScope) throws -> Bool {
    let database = try requireDatabase()
    return try deleteInstruction(in: database, scope: scope)
  }

  func instruction(scope: HarnessInstructionScope) -> String? {
    guard isAvailable else { return nil }
    switch scope {
    case .global:
      return instructionState.globalInstruction
    case .repository(let commonDir):
      return instructionState.repositoryInstructions[commonDir]
    case .workspace(let workspaceId):
      return instructionState.workspaceInstructions[workspaceId]
    }
  }

  func setSharedInstructionPolicy(
    _ mode: HarnessSharedInstructionMode,
    file: HarnessSharedInstructionFile,
    agent: HarnessAgentKind,
    scope: HarnessSharedPolicyScope,
    at: Date = Date()
  ) throws {
    let database = try requireDatabase()
    let key = HarnessSharedPolicyKey(file: file, agent: agent)
    let storedAt = HarnessConfigPersistence.storedInstant(at)
    do {
      switch scope {
      case .global:
        try database.transaction {
          try database.upsertGlobalSharedPolicy(mode, key: key, updatedAt: storedAt)
        }
        instructionState.globalSharedPolicies[key] = mode
      case .repository(let commonDir):
        try database.transaction {
          try database.upsertRepositorySharedPolicy(
            mode, commonDir: commonDir, key: key, updatedAt: storedAt)
        }
        instructionState.repositorySharedPolicies[commonDir, default: [:]][key] = mode
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  @discardableResult
  func removeSharedInstructionPolicy(
    file: HarnessSharedInstructionFile,
    agent: HarnessAgentKind,
    scope: HarnessSharedPolicyScope
  ) throws -> Bool {
    let database = try requireDatabase()
    let key = HarnessSharedPolicyKey(file: file, agent: agent)
    do {
      switch scope {
      case .global:
        let removed = try database.transaction {
          try database.deleteGlobalSharedPolicy(key: key)
        }
        instructionState.globalSharedPolicies.removeValue(forKey: key)
        return removed
      case .repository(let commonDir):
        let removed = try database.transaction {
          try database.deleteRepositorySharedPolicy(commonDir: commonDir, key: key)
        }
        instructionState.repositorySharedPolicies[commonDir]?.removeValue(forKey: key)
        if instructionState.repositorySharedPolicies[commonDir]?.isEmpty == true {
          instructionState.repositorySharedPolicies.removeValue(forKey: commonDir)
        }
        return removed
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func sharedInstructionPolicy(
    file: HarnessSharedInstructionFile,
    agent: HarnessAgentKind,
    scope: HarnessSharedPolicyScope
  ) -> HarnessSharedInstructionMode? {
    guard isAvailable else { return nil }
    let key = HarnessSharedPolicyKey(file: file, agent: agent)
    switch scope {
    case .global:
      return instructionState.globalSharedPolicies[key]
    case .repository(let commonDir):
      return instructionState.repositorySharedPolicies[commonDir]?[key]
    }
  }

  func resolveSharedInstructionPolicy(
    file: HarnessSharedInstructionFile,
    agent: HarnessAgentKind,
    commonDir: HarnessGitCommonDir?
  ) -> HarnessResolvedSharedPolicy {
    guard isAvailable else { return .defaultPolicy }
    return HarnessResolvedSharedPolicy.resolve(
      file: file,
      agent: agent,
      commonDir: commonDir,
      global: instructionState.globalSharedPolicies,
      repository: instructionState.repositorySharedPolicies
    )
  }

  private func deleteInstruction(
    in database: HarnessConfigDatabase, scope: HarnessInstructionScope
  ) throws -> Bool {
    do {
      let removed = try database.transaction {
        switch scope {
        case .global:
          try database.deleteGlobalInstruction()
        case .repository(let commonDir):
          try database.deleteRepositoryInstruction(commonDir: commonDir)
        case .workspace(let workspaceId):
          try database.deleteWorkspaceInstruction(workspaceId: workspaceId)
        }
      }
      storeInstructionInCache(nil, scope: scope)
      return removed
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  private func storeInstructionInCache(_ content: String?, scope: HarnessInstructionScope) {
    switch scope {
    case .global:
      instructionState.globalInstruction = content
    case .repository(let commonDir):
      instructionState.repositoryInstructions[commonDir] = content
    case .workspace(let workspaceId):
      instructionState.workspaceInstructions[workspaceId] = content
    }
  }
}
