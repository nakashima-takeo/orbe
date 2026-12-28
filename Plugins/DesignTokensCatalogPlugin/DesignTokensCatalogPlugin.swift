import Foundation
import PackagePlugin

@main
struct DesignTokensCatalogPlugin: BuildToolPlugin {
  func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
    let directory = context.package.directoryURL.appending(path: "Sources/Orbe/DesignSystem")
    let pattern =
      #/DesignTokens(?:\+(?!(?:Glass|SwiftUI|HarnessTextMetrics)\.swift$)[^/]+)?\.swift/#
    let inputs = target.recursiveTargetDependencies
      .compactMap { $0 as? SwiftSourceModuleTarget }
      .flatMap { $0.sourceFiles.map(\.url) }
      .filter {
        $0.deletingLastPathComponent().path == directory.path
          && $0.lastPathComponent.wholeMatch(of: pattern) != nil
      }
      .sorted { $0.path < $1.path }
    guard !inputs.isEmpty else {
      Diagnostics.error("デザイントークンの定義ファイルが見つかりません。")
      return []
    }

    let tool = try context.tool(named: "DesignTokensCatalogGenerator")
    let output = context.pluginWorkDirectoryURL.appending(
      path: "DesignTokensCatalog.generated.swift")
    return [
      .buildCommand(
        displayName: "デザイントークンの参照カタログを生成",
        executable: tool.url,
        arguments: [output.path] + inputs.map(\.path),
        inputFiles: inputs,
        outputFiles: [output]
      )
    ]
  }
}
