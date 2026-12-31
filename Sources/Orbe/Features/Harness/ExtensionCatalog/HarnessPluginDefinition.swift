import Foundation

struct HarnessPluginDefinition: Equatable, Sendable {
  let format: HarnessPluginFormat
  let outcome: HarnessPluginManifestParser.Outcome
  var supplement: HarnessPluginDeclarations?

  var layout: HarnessPackageLayout {
    .plugin(format: format, declarations: outcome.declarations, supplement: supplement)
  }

  static func combining(
    _ manifest: Self?, with item: HarnessMarketplaceItem?
  ) -> Result<Self?, HarnessExtensionDiagnostic> {
    guard let item else { return .success(manifest) }
    guard let manifest else {
      return .success(Self(format: item.format.pluginFormat, outcome: item.outcome))
    }
    guard item.format == .claude else { return .success(manifest) }
    guard item.isStrict else {
      guard manifest.format == .claude else {
        return .success(Self(format: item.format.pluginFormat, outcome: item.outcome))
      }
      guard item.declaresComponents else { return .success(manifest) }
      return .failure(
        .error(
          .conflictingDefinitions,
          "マニフェスト（\(manifest.format.manifestPath)）と、strict が false のマーケットプレイスの項目が両方とも定義しているため、"
            + "読み込めません。"))
    }
    var outcome = manifest.outcome
    outcome.unsupportedComponents.formUnion(item.outcome.unsupportedComponents)
    outcome.hookPaths += item.outcome.hookPaths
    for diagnostic in item.outcome.diagnostics {
      HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &outcome.diagnostics)
    }
    return .success(
      Self(format: manifest.format, outcome: outcome, supplement: item.outcome.declarations))
  }
}
