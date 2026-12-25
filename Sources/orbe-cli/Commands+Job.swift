import Foundation

let jobUsageLines = jobDefinitionUsageLines + jobRunUsageLines

let jobUsage = """
  orb job — register, run and inspect jobs

  USAGE:
  \(usageBlock(jobUsageLines))

  \(jobDefinitionUsageNotes)
  \(jobRunUsageNotes)
  """

func runJob(_ args: [String]) -> Never {
  let actions = jobDefinitionActions.merging(jobRunActions) { _, _ in
    preconditionFailure("操作が 2 つの表にある")
  }
  commandGroup(args, "job", actions, jobUsage)
}
