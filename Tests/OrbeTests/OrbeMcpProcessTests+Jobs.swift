import OrbeTestSupport
import XCTest

@testable import Orbe

extension OrbeMcpProcessTests {
  func serveJobs(of control: ControlProcess) {
    let jobs = MainActor.assumeIsolated {
      let jobs = JobRunner(
        extensionCatalog: { _ in nil }, workspaceFolder: { _ in TestScratch.caseDir.path },
        windowUsage: { WorktreeUsage() },
        harness: JobConversations(control.target.harnessRuntime))
      var isReady = false
      jobs.whenReady { isReady = true }
      pumpMain(until: { isReady }, "ジョブを操作できるようにならない")
      return jobs
    }
    ControlServer.shared.jobs = jobs
    addTeardownBlock {
      ControlServer.shared.jobs = nil
      MainActor.assumeIsolated { jobs.close() }
    }
  }

  func testJobToolDescriptionsMatchTheControlLimits() throws {
    func range(_ limit: IntLimit) -> String {
      "（\(limit.range.lowerBound)〜\(limit.range.upperBound)。既定 \(limit.defaultValue)）"
    }
    let expected = [
      ("job_dry_run", "days", range(JobLimits.dryRunDays)),
      ("job_plan_list", "days", range(JobLimits.planDays)),
      ("job_run_list", "limit", range(JobLimits.runsPerPage)),
      ("job_run_log", "tailBytes", range(JobLimits.logTailBytes)),
      (
        "job_run_wait", "timeoutMs",
        "（既定 \(WaitTimeout.promptDefaultMs)・上限 \(WaitTimeout.maxMs)）"
      ),
      ("job_emit", "payload", "（\(JobLimits.emittedPayloadBytes / 1024) KB まで）"),
      ("job_run_get", "full", "\(JobLimits.shownValueBytes / 1024) KB を超えて"),
    ]
    let tools = ControlProcess.mcpToolsList()

    for (name, property, text) in expected {
      let tool = try XCTUnwrap(tools.first { $0["name"] as? String == name }, name)
      let schema = tool["inputSchema"] as? [String: Any]
      let properties = schema?["properties"] as? [String: [String: Any]]
      let description = try XCTUnwrap(properties?[property]?["description"] as? String, name)
      XCTAssertTrue(description.contains(text), "\(name).\(property): \(description)")
    }
  }
}
