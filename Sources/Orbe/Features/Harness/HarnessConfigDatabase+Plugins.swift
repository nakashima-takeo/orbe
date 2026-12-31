import Foundation

extension HarnessConfigDatabase {
  func upsertRegisteredPlugin(_ plugin: HarnessRegisteredPlugin) throws {
    let kind: String
    let location: String
    switch plugin.source {
    case .local(let path): (kind, location) = (Self.localKind, path)
    case .gitHub(let gitHub): (kind, location) = (Self.gitHubKind, gitHub.remote.url)
    }
    let gitHub = plugin.gitHub
    try db.run(
      """
      INSERT INTO registered_plugins (
        id, kind, location, ref, subpath, marketplace_plugin, commit_sha, auto_update,
        registered_at, updated_at
      )
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        commit_sha = excluded.commit_sha,
        auto_update = excluded.auto_update,
        updated_at = excluded.updated_at
      """,
      [
        .text(plugin.id), .text(kind), .text(location), .optional(gitHub?.ref?.text),
        .optional(gitHub?.subpath), .optional(gitHub?.marketplacePlugin),
        .optional(gitHub?.commit), .integer(gitHub?.autoUpdate == true ? 1 : 0),
        .date(plugin.registeredAt), .date(plugin.updatedAt),
      ])
  }

  func deleteRegisteredPlugin(id: String) throws -> Bool {
    try db.run("DELETE FROM registered_plugins WHERE id = ?", [.text(id)])
    return try changesCount() > 0
  }

  func loadAndVerifyRegisteredPlugins() throws -> [HarnessRegisteredPlugin] {
    try db.select(
      """
      SELECT id, kind, location, ref, subpath, marketplace_plugin, commit_sha, auto_update,
        registered_at, updated_at
      FROM registered_plugins
      ORDER BY rowid
      """, []
    ) { row in
      guard let id = row.text(at: 0), HarnessIdentifier.isValidPluginName(id),
        let source = Self.decodeSource(row),
        let registeredAt = row.optionalInt64(at: 8), let updatedAt = row.optionalInt64(at: 9)
      else { throw Self.corrupt("invalid registered_plugins row") }
      return HarnessRegisteredPlugin(
        id: id, source: source, registeredAt: Date(millisSince1970: registeredAt),
        updatedAt: Date(millisSince1970: updatedAt))
    }
  }

  private static let localKind = "local"
  private static let gitHubKind = "github"

  private static func decodeSource(_ row: SQLiteStatement) -> HarnessRegisteredPlugin.Source? {
    guard let kind = row.text(at: 1), let location = row.text(at: 2) else { return nil }
    if kind == localKind {
      return HarnessRegisteredPlugin.isValidLocalPath(location) ? .local(path: location) : nil
    }
    let ref = row.text(at: 3)
    let subpath = row.text(at: 4)
    let marketplacePlugin = row.text(at: 5)
    guard kind == gitHubKind, let remote = HarnessPluginRemote(url: location),
      let commit = row.text(at: 6), HarnessPluginRef.isCommit(commit),
      ref.map({ HarnessPluginRef($0) != nil }) ?? true,
      subpath.map(HarnessRegisteredPlugin.isValidSubpath) ?? true,
      marketplacePlugin.map(HarnessRegisteredPlugin.isValidMarketplacePluginName) ?? true
    else { return nil }
    return .gitHub(
      HarnessRegisteredPlugin.GitHub(
        remote: remote, ref: ref.flatMap(HarnessPluginRef.init), subpath: subpath,
        marketplacePlugin: marketplacePlugin, commit: commit,
        autoUpdate: row.optionalInt64(at: 7) == 1))
  }
}
