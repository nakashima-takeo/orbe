import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
struct HarnessExtensionShotFixture {
  typealias Fixture = ExtensionCatalogFixture

  let base: URL
  let userRoot: URL
  let repoDir: URL
  let store: HarnessConfigStore
  let target: HarnessRepositoryTarget
  let workspaceId: UUID

  var context: HarnessSettingsContext {
    let pathDir = base.appendingPathComponent("bin", isDirectory: true)
    let adaptersDir = base.appendingPathComponent("adapters", isDirectory: true)
    return HarnessSettingsContext(
      configStore: store, workspaceId: workspaceId, workspaceName: "orbe-dev",
      repositoryTarget: target,
      adapterResolver: HarnessAdapterResolver(
        adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path }),
      userRoot: userRoot,
      resolveModelOptions: Self.modelOptions)
  }

  private static func modelOptions(_ kind: HarnessAgentKind) -> HarnessModelCatalogResolvedOptions {
    let values: [String] =
      switch kind {
      case .claude: ["claude-opus-4-7", "claude-sonnet-4-6"]
      case .codex: ["gpt-5.4", "gpt-5.4-mini"]
      case .agy: ["gemini-4-neon"]
      }
    let choice = HarnessModelChoice(
      configId: "model", currentValue: values.first ?? "",
      options: values.map { HarnessACPSelectOption(value: $0, name: $0) })
    return HarnessModelCatalogResolvedOptions(
      source: .cached, options: HarnessModelCatalog.sanitizeOptions(from: choice))
  }

  private static func installAgents(base: URL) throws {
    let pathDir = base.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(
      at: base.appendingPathComponent("adapters", isDirectory: true),
      withIntermediateDirectories: true)
    for kind in HarnessAgentKind.allCases {
      try Fixture.executable(at: pathDir.appendingPathComponent(kind.pathExecutable))
    }
  }

  static func make(name: String, standalone: Bool = true) throws -> HarnessExtensionShotFixture {
    let base = TestScratch.caseDir.appendingPathComponent(
      "\(name)-\(UUID().uuidString)", isDirectory: true)
    let repoDir = base.appendingPathComponent("orbe-demo", isDirectory: true)
    let userRoot = base.appendingPathComponent("user-home", isDirectory: true)
    try FileManager.default.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
    try installAgents(base: base)
    if standalone {
      try writePlugins(userRoot: userRoot, orbe: repoDir.appendingPathComponent(".orbe"))
      try writeUserStandalone(userRoot)
      try writeRepositoryStandalone(repoDir)
    }
    let store = HarnessConfigStore.open(folder: base.appendingPathComponent("config-db"))
    try store.setPluginEnabled(false, for: "formatter", scope: .global)
    return HarnessExtensionShotFixture(
      base: base, userRoot: userRoot, repoDir: repoDir, store: store,
      target: try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path)),
      workspaceId: UUID())
  }

  func trustRepository() throws {
    try store.setRepositoryTrust(scope: target.scope)
  }

  private static func writePlugins(userRoot: URL, orbe: URL) throws {
    let plugins = userRoot.appendingPathComponent("plugins", isDirectory: true)
    let auto = plugins.appendingPathComponent("auto", isDirectory: true)
    try Fixture.write(
      #"{"name": "auto", "displayName": "Auto Kit", "version": "0.3.0", "description": "計画とレビューのエージェント"}"#,
      to: auto.appendingPathComponent("plugin.json"))
    try Fixture.agent(
      in: auto, "review/review", description: "差分をレビューするエージェント", body: "根拠と再現手順を添えて指摘してください。")
    try Fixture.agent(in: auto, "plan", description: "実装計画を立てるエージェント")
    try Fixture.skill(in: auto, "triage-notes", description: "調査メモを整理する", body: "要点を箇条書きで整理します。")

    let formatter = plugins.appendingPathComponent("formatter", isDirectory: true)
    try Fixture.write(
      #"{"name": "formatter"}"#, to: formatter.appendingPathComponent("plugin.json"))
    try Fixture.agent(in: formatter, "fixer", description: "整形の修正担当")
    try Fixture.mcp(
      in: plugins.appendingPathComponent("web-search"),
      #"{"mcpServers": {"docs": {"type": "http", "url": "https://mcp.example.com/docs"}}}"#)
    try Fixture.write(
      #"{"name": "notes", "description": "個人用の議事メモ整理"}"#,
      to: plugins.appendingPathComponent("notes/plugin.json"))
    try Fixture.write(
      #"{"name": "notes", "description": "チーム版の議事メモ整理"}"#,
      to: orbe.appendingPathComponent("plugins/notes/plugin.json"))
  }

  private static func writeUserStandalone(_ userRoot: URL) throws {
    try Fixture.agent(
      in: userRoot, "review/reviewer", description: "個人のレビュー担当", body: "設計上の問題を優先して指摘してください。")
    try Fixture.agent(in: userRoot, "writer", description: "文書の下書き担当")
    try Fixture.skill(in: userRoot, "lint-check", description: "フォーマットと静的解析を実行")
    try Fixture.mcp(
      in: userRoot,
      #"""
      {"mcpServers": {"docs": {"command": "/bin/echo", "args": ["docs"]},
       "search": {"command": "uvx", "args": ["search-mcp"], "env": {"SEARCH_REGION": "jp"}}}}
      """#)
    try Fixture.hooks(
      in: userRoot, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
  }

  private static func writeRepositoryStandalone(_ repoDir: URL) throws {
    let orbe = repoDir.appendingPathComponent(".orbe", isDirectory: true)
    try Fixture.agent(
      in: orbe, "review/reviewer", description: "チームのレビュー担当", body: "チームの規約に沿って指摘してください。")
    try Fixture.agent(in: orbe, "review/triage", description: "不具合の\u{200B}切り分け担当")
    try Fixture.agent(in: orbe, "audit", description: "監査担当")
    try Fixture.write(
      "---\nname: audit\ndescription: 監査担当\n---\n",
      to: orbe.appendingPathComponent("agents/review/check.md"))
    try Fixture.mcp(in: orbe, #"{"mcpServers": {"search": "broken"}}"#)
    try Fixture.hooks(
      in: orbe,
      #"{"hooks": {"Stop": [{"command": "/bin/sh", "args": ["scripts/notify.sh"]}]}}"#)
    try Fixture.skill(in: orbe, "release-notes", description: "リリースノートを作成する")
    try "# CLAUDE.md\n\n- 設計の一貫性と最小差分を優先する。\n- 変更後は lint とテストを通す。\n".write(
      to: repoDir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
    try "# AGENTS.md\n\n- レビュー指摘には根拠と再現手順を添える。\n".write(
      to: repoDir.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
  }
}
