import Foundation

// `orb job <操作>` の振り分けと usage。操作は `Commands+Job<種類>.swift` が持つ。引数は、フラグの抽出 → --help →
// 残余の検査 → 制御 API を呼ばずに行う構文の検証（違反は exit 2）→ 宛先の解決、の順に扱う。

let jobUsageLines = jobDefinitionUsageLines

let jobUsage = """
  orb job — register and inspect jobs

  USAGE:
  \(usageBlock(jobUsageLines))

  \(jobDefinitionUsageNotes)
  """

func runJob(_ args: [String]) -> Never { commandGroup(args, "job", jobDefinitionActions, jobUsage) }
