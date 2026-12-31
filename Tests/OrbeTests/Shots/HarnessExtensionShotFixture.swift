import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
struct HarnessExtensionShotFixture {
  typealias Fixture = ExtensionCatalogFixture

  enum Contents {
    case all
    case unsupportedComponentsOnly
    case empty
  }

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

  static func make(
    name: String, contents: Contents = .all
  ) throws -> HarnessExtensionShotFixture {
    let base = TestScratch.caseDir.appendingPathComponent(
      "\(name)-\(UUID().uuidString)", isDirectory: true)
    let repoDir = base.appendingPathComponent("orbe-demo", isDirectory: true)
    let userRoot = base.appendingPathComponent("user-home", isDirectory: true)
    try FileManager.default.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
    try installAgents(base: base)
    let repositoryPlugins = repoDir.appendingPathComponent(".orbe/plugins", isDirectory: true)
    if contents != .empty {
      try writeClaudePlugin(Fixture.registeredFolder("release-kit", for: userRoot))
      try writeCursorPlugin(repositoryPlugins.appendingPathComponent("style-guide"))
    }
    if contents == .all {
      try writePlugins(userRoot: userRoot, repository: repositoryPlugins)
      try writeUserStandalone(userRoot)
      try writeRepositoryStandalone(repoDir)
    }
    let store = HarnessConfigStore.open(folder: base.appendingPathComponent("config-db"))
    for plugin in Fixture.registeredPlugins(for: userRoot) {
      try store.saveRegisteredPlugin(plugin)
    }
    try store.setPluginEnabled(false, for: "formatter", scope: .global)
    return HarnessExtensionShotFixture(
      base: base, userRoot: userRoot, repoDir: repoDir, store: store,
      target: try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path)),
      workspaceId: UUID())
  }

  func trustRepository() throws {
    try store.setRepositoryTrust(scope: target.scope)
  }

  private static func writePlugins(userRoot: URL, repository: URL) throws {
    let auto = Fixture.registeredFolder("auto", for: userRoot)
    try Fixture.write(
      #"{"name": "auto", "displayName": "Auto Kit", "version": "0.3.0", "description": "計画とレビューのエージェント"}"#,
      to: auto.appendingPathComponent("plugin.json"))
    try Fixture.agent(
      in: auto, "review/review", description: "差分をレビューするエージェント", body: "根拠と再現手順を添えて指摘してください。")
    try Fixture.agent(in: auto, "plan", description: "実装計画を立てるエージェント")
    try Fixture.skill(in: auto, "triage-notes", description: "調査メモを整理する", body: "要点を箇条書きで整理します。")

    let formatter = Fixture.registeredFolder("formatter", for: userRoot)
    try Fixture.write(
      #"{"name": "formatter"}"#, to: formatter.appendingPathComponent("plugin.json"))
    try Fixture.agent(in: formatter, "fixer", description: "整形の修正担当")
    try Fixture.mcp(
      in: Fixture.registeredFolder("web-search", for: userRoot),
      #"{"mcpServers": {"docs": {"type": "http", "url": "https://mcp.example.com/docs"}}}"#)
    try Fixture.mcp(
      in: Fixture.registeredFolder("ticket-sync", for: userRoot),
      #"{"mcpServers": {"ticket-sync": {"command": "uvx", "args": ["ticket-sync"], "cwd": "/srv"}}}"#
    )
    try Fixture.write(
      #"{"name": "notes", "description": "個人用の議事メモ整理"}"#,
      to: Fixture.registeredFolder("notes", for: userRoot).appendingPathComponent("plugin.json"))
    try Fixture.write(
      #"{"name": "notes", "description": "チーム版の議事メモ整理"}"#,
      to: repository.appendingPathComponent("notes/plugin.json"))
    try writePluginWithSkippedServers(repository.appendingPathComponent("ops-tools"))
  }

  private static func writeClaudePlugin(_ root: URL) throws {
    try Fixture.write(
      #"""
      {"name": "release-kit", "displayName": "Release Kit", "version": "1.4.0",
       "description": "リリース作業の手順と確認", "author": {"name": "Example Team"}, "license": "MIT"}
      """#, to: root.appendingPathComponent(".claude-plugin/plugin.json"))
    try Fixture.write(
      "---\ndescription: リリースを実行する\n---\n", to: root.appendingPathComponent("commands/release.md"))
    try Fixture.write(
      #"{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "true"}]}]}}"#,
      to: root.appendingPathComponent("hooks/hooks.json"))
    try Fixture.agent(
      in: root, "release-manager", description: "リリースの進行を管理する",
      body: "${CLAUDE_PLUGIN_ROOT}/docs/checklist.md の順に確認してください。")
    try Fixture.skill(
      in: root, "release-check",
      description: ">\n  リリース前の確認を行う。\n  Use when: 版を上げる前、または配布物を作る前",
      body: "変更履歴と版番号を照合します。")
  }

  private static func writeCursorPlugin(_ root: URL) throws {
    try Fixture.write(
      #"{"name": "style-guide", "version": "0.2.0", "description": "コードの書き方の規約"}"#,
      to: root.appendingPathComponent(".cursor-plugin/plugin.json"))
    try Fixture.write(
      "---\ndescription: Swift の規約\nglobs: [\"**/*.swift\"]\n---\n",
      to: root.appendingPathComponent("rules/swift.mdc"))
    try Fixture.skill(
      in: root, "review-style", description: "規約に沿っているかを確かめる", body: "規約と差分を照合します。")
  }

  private static func writePluginWithSkippedServers(_ root: URL) throws {
    try Fixture.write(
      #"{"name": "ops-tools", "displayName": "Operations Tools", "description": "障害対応と運用の道具"}"#,
      to: root.appendingPathComponent(".claude-plugin/plugin.json"))
    try Fixture.write(
      #"""
      {"mcpServers": {
        "archive": {"command": "npx", "args": ["archive-mcp"], "disabled": true},
        "metrics": {"type": "http", "url": "https://metrics.example.com/mcp", "timeout": 30},
        "tickets": {"type": "http", "url": "https://tickets.example.com/mcp",
          "oauth": {"clientId": "ops-tools"}},
        "warehouse-production-read-replica": {"command": "warehouse-mcp", "cwd": "/srv/warehouse",
          "env": {"WAREHOUSE_ENDPOINT": "${user_config.WAREHOUSE_PRODUCTION_READ_REPLICA_ENDPOINT_URL}"}}
      }}
      """#, to: root.appendingPathComponent(".mcp.json"))
    try Fixture.skill(
      in: root, "incident-report", description: "障害の報告書を作成する", body: "時系列と影響範囲をまとめます。")
    try Fixture.write(
      "---\nname: incident-report\ndescription: 当番向けに障害の一次報告を作成する\n---\n影響範囲を 3 行で伝えます。\n",
      to: root.appendingPathComponent(
        "skills/platform/observability/on-call/escalation-and-postmortem/incident-report/SKILL.md"))
  }

  private static func writeUserStandalone(_ userRoot: URL) throws {
    try Fixture.agent(
      in: userRoot, "review/reviewer", description: "個人のレビュー担当", body: "設計上の問題を優先して指摘してください。")
    try Fixture.agent(in: userRoot, "writer", description: "文書の下書き担当")
    try Fixture.skill(in: userRoot, "lint-check", description: "フォーマットと静的解析を実行")
    try Fixture.mcp(
      in: userRoot,
      #"""
      {"mcpServers": {
       "archive": {"command": "uvx", "args": ["archive-mcp"], "disabled": true},
       "docs": {"command": "/bin/echo", "args": ["docs"], "timeout": 30},
       "tickets": {"type": "http", "url": "https://tickets.example.com/mcp",
         "oauth": {"clientId": "orbe"}},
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
