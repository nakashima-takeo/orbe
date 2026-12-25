import OrbeJobCore
import XCTest

final class JobGraphTests: XCTestCase {
  private static let here = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
  private static let there = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

  private func issues(
    of id: String, in workspace: UUID = here, among jobs: [Fields], there others: [Fields] = []
  ) throws -> [JobDefinitionIssue] {
    var all: [JobKey: JobDefinition] = [:]
    for (workspace, jobs) in [(Self.here, jobs), (Self.there, others)] {
      for job in try jobs.map(Fixture.define) {
        all[JobKey(workspace: workspace, id: job.id)] = job
      }
    }
    let graph = JobGraph(
      all, calendars: [], resources: [], workspaces: [Self.here, Self.there])
    return graph.issues(of: JobKey(workspace: workspace, id: id))
  }

  private func job(_ id: String, _ fields: Fields = [:], calling called: String? = nil) -> Fields {
    let step = called.map { Fixture.subjob("call", $0) } ?? Fixture.command("run")
    return Fixture.job(fields.merging(["id": id]) { $1 }, steps: [step])
  }

  private func after(_ job: String, in workspace: UUID = here) -> Fields {
    let fields: Fields = ["job": job, "workspaceId": workspace.uuidString]
    return ["triggers": [Fixture.trigger("done", "jobCompleted", fields)]]
  }

  func testJobsThatStartEachOtherAreRejectedWithTheRoute() throws {
    let calls = [job("a", calling: "b"), job("b", calling: "c"), job("c", calling: "a")]
    XCTAssertEqual(
      try issues(of: "a", among: calls).map(\.message), ["steps[0].job: cycle: a -> b -> c -> a"])
    XCTAssertEqual(
      try issues(of: "a", among: [job("a", calling: "a")]).map(\.place), ["steps[0].job"])
    XCTAssertEqual(
      try issues(of: "a", among: [job("a", after("a"))]).map(\.place), ["triggers[0].job"])

    let restarts = [job("a", after("b"), calling: "b"), job("b")]
    XCTAssertEqual(try issues(of: "a", among: restarts).map(\.place), ["steps[0].job"])
    XCTAssertEqual(try issues(of: "b", among: restarts).map(\.place), ["id"])
  }

  func testTheSameIDInAnotherWorkspaceIsAnotherJob() throws {
    let follows = job("a", after("a", in: Self.there))
    XCTAssertEqual(try issues(of: "a", among: [follows], there: [job("a")]), [])
    XCTAssertEqual(
      try issues(of: "a", among: [follows], there: [job("a", after("a", in: Self.here))]).map(
        \.place),
      ["triggers[0].job"])
    XCTAssertEqual(
      try issues(of: "a", among: [job("a", calling: "b")], there: [job("b")]).map(\.place),
      ["steps[0].job"])
    XCTAssertEqual(try issues(of: "a", among: [follows]).map(\.place), ["triggers[0].job"])
  }

  func testSubjobsNestUpTo10Levels() throws {
    func chain(_ levels: Int) -> [Fields] {
      (0...levels).map { job("j\($0)", calling: $0 == levels ? nil : "j\($0 + 1)") }
    }
    for id in ["j0", "j5", "j10"] {
      XCTAssertEqual(try issues(of: id, among: chain(10)), [], id)
      XCTAssertEqual(try issues(of: id, among: chain(11)).map(\.place), ["steps[0].job"], id)
    }
    XCTAssertEqual(try issues(of: "j11", among: chain(11)).map(\.place), ["id"])
  }

  func testACalledJobRequestsOnlyResourcesItsCallerHolds() throws {
    func places(job held: [String], step: [String] = []) throws -> [[String]] {
      let call = Fixture.subjob("call", "middle", ["resources": step])
      let jobs = [
        Fixture.job(["id": "outer", "resources": held], steps: [call]),
        job("middle", calling: "inner"),
        Fixture.job(["id": "inner"], steps: [Fixture.command("run", ["resources": ["gpu"]])]),
      ]
      return try ["outer", "middle", "inner"].map { try issues(of: $0, among: jobs).map(\.place) }
    }
    let rejected = [["steps[0].job"], ["steps[0].job"], ["steps[0].resources"]]
    XCTAssertEqual(try places(job: ["simulator"]), rejected)
    XCTAssertEqual(try places(job: [], step: ["simulator"]), rejected)
    XCTAssertEqual(try places(job: ["simulator", "gpu"], step: ["simulator"]), rejected)

    XCTAssertEqual(try places(job: ["simulator", "gpu"]), [[], [], []])
    XCTAssertEqual(try places(job: []), [[], [], []])

    let jobs = [
      job("outer", ["resources": ["simulator"]], calling: "inner"),
      job("inner", ["resources": ["gpu"]]),
    ]
    XCTAssertEqual(try issues(of: "outer", among: jobs).map(\.place), ["steps[0].job"])
    XCTAssertEqual(try issues(of: "inner", among: jobs).map(\.place), ["resources"])
  }

  func testAWatchThatMissesChangesDuringARunIsWarned() throws {
    let watch = Fixture.trigger(
      "w", "watchCommand", ["shell": "ls", "intervalSeconds": 60, "on": "outputChanged"])
    let key = JobKey(workspace: Self.here, id: "job")
    for (concurrency, places) in [("skip", ["triggers[0]"]), ("queue", [])] {
      let definition = try Fixture.define(
        job("job", ["triggers": [watch], "concurrency": ["kind": concurrency]]))
      let graph = JobGraph([key: definition], calendars: [], resources: [], workspaces: [])
      XCTAssertEqual(graph.warnings(of: key).map(\.place), places)
    }
  }

  func testValuesPassedToASubjobMustFitItsParams() throws {
    let build = job(
      "build",
      [
        "params": [
          "branch": Fields(), "jobs": ["type": "number"],
          "clean": ["type": "boolean", "default": true],
        ]
      ])
    func places(passing params: Fields) throws -> Set<String> {
      let caller = Fixture.job(
        ["id": "caller", "params": ["jobs": ["default": "4"]]],
        steps: [Fixture.subjob("call", "build", ["params": params])])
      XCTAssertEqual(try issues(of: "build", among: [caller, build]), [])
      return Set(try issues(of: "caller", among: [caller, build]).map(\.place))
    }
    XCTAssertEqual(try places(passing: ["branch": "main", "jobs": "4"]), [])
    XCTAssertEqual(try places(passing: ["branch": "main", "jobs": "{{params.jobs}}"]), [])
    XCTAssertEqual(
      try places(passing: ["jobs": "many", "clean": 1, "brnch": "main"]),
      ["steps[0].params", "steps[0].params.jobs", "steps[0].params.clean", "steps[0].params.brnch"])
  }
}
