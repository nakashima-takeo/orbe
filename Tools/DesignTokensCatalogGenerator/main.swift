import DesignTokensCatalogCore
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let inputs = arguments.dropFirst().map { URL(fileURLWithPath: $0) }
guard let output = arguments.first, !inputs.isEmpty,
  inputs.allSatisfy({ DesignTokensSourceScanner.isTokenFile($0.lastPathComponent) })
else {
  FileHandle.standardError.write(Data("出力先とデザイントークンの定義ファイルを指定してください。\n".utf8))
  exit(EXIT_FAILURE)
}
try DesignTokensSourceScanner.generate(inputs: inputs, output: URL(fileURLWithPath: output))
