import SwiftUI

/// パッケージ（プラグインまたは `.orbe/` 直下の単発）の要素一覧。実行に影響する順（MCP サーバー → フック →
/// 役割 → スキル）に、存在する種類だけを件数付きで並べる。
struct HarnessExtensionPackageItemsView: View {
  let items: HarnessExtensionPackageItems
  let onCopyRaw: (String) -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      if !items.mcpServers.isEmpty {
        group(.settingsHarnessExtCountMcp, Self.headingCount(items.mcpServers)) {
          ForEach(Array(items.mcpServers.items.enumerated()), id: \.offset) { _, item in
            HarnessExtensionMCPRow(item: item)
          }
          HarnessExtensionOmittedNote(count: items.mcpServers.omitted)
        }
      }
      if !items.hooks.isEmpty {
        group(.settingsHarnessExtCountHooks, Self.headingCount(items.hooks)) {
          if let note = items.hooksNote {
            Text(note)
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
              .fixedSize(horizontal: false, vertical: true)
          }
          ForEach(Array(items.hooks.items.enumerated()), id: \.offset) { _, item in
            HarnessExtensionHookRow(item: item)
          }
          HarnessExtensionOmittedNote(count: items.hooks.omitted)
        }
      }
      if !items.roles.isEmpty {
        group(.settingsHarnessExtCountRoles, Self.headingCount(items.roles)) {
          ForEach(Array(items.roles.items.enumerated()), id: \.offset) { _, item in
            HarnessExtensionDocumentRow(item: item, kind: .role, onCopyRaw: onCopyRaw)
          }
          HarnessExtensionOmittedNote(count: items.roles.omitted)
        }
      }
      if !items.skills.isEmpty {
        group(.settingsHarnessExtCountSkills, Self.headingCount(items.skills)) {
          ForEach(Array(items.skills.items.enumerated()), id: \.offset) { _, item in
            HarnessExtensionDocumentRow(item: item, kind: .skill, onCopyRaw: onCopyRaw)
          }
          HarnessExtensionOmittedNote(count: items.skills.omitted)
        }
      }
      HarnessExtensionDiagnosticList(section: items.diagnostics)
      if items.incomplete {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.settingsHarnessExtPackageIncomplete))
      }
    }
  }

  private static func headingCount<Item>(_ section: HarnessExtensionPreviewSection<Item>) -> Int {
    section.displayCount ?? section.count
  }

  private func group<Content: View>(
    _ key: L10nKey, _ count: Int, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.step) {
      Text(l10n.format(key, count))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
      content()
    }
  }
}
