import Foundation

extension HarnessConfigStore {
  var registeredPlugins: [HarnessRegisteredPlugin] { extensionState.registeredPlugins }

  func registeredPlugin(_ id: String) -> HarnessRegisteredPlugin? {
    registeredPlugins.first { $0.id == id }
  }

  @discardableResult
  func saveRegisteredPlugin(_ plugin: HarnessRegisteredPlugin) throws -> HarnessRegisteredPlugin {
    let database = try requireDatabase()
    guard HarnessIdentifier.isValidPluginName(plugin.id) else {
      throw HarnessConfigStoreError.invalidPluginName(plugin.id)
    }
    var stored = plugin
    stored.registeredAt = HarnessConfigPersistence.storedInstant(plugin.registeredAt)
    stored.updatedAt = HarnessConfigPersistence.storedInstant(plugin.updatedAt)
    do {
      try database.transaction { try database.upsertRegisteredPlugin(stored) }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    if let index = registeredPlugins.firstIndex(where: { $0.id == plugin.id }) {
      extensionState.registeredPlugins[index] = stored
    } else {
      extensionState.registeredPlugins.append(stored)
    }
    notifyChange(.pluginRegistration)
    return stored
  }

  @discardableResult
  func removeRegisteredPlugin(_ id: String) throws -> Bool {
    let database = try requireDatabase()
    let removed: Bool
    do {
      removed = try database.transaction { try database.deleteRegisteredPlugin(id: id) }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    extensionState.registeredPlugins.removeAll { $0.id == id }
    notifyChange(.pluginRegistration)
    return removed
  }
}
