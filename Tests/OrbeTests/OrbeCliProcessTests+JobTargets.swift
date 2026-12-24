import XCTest

/// 実行と予定の回の操作で、対象が決まらない引数を、送らずに拒否すること。
///
/// 壊れると何が起きるか: 指定の一部を黙って無視し、意図と違う回やステップを操作する。
extension OrbeCliProcessTests {
  func testAnAmbiguousTargetOfAJobOperationIsRejected() {
    let run = UUID().uuidString
    let at = ["--at", "2027-01-15T09:00:00Z"]
    for (args, message) in [
      (["skip", run, "--step", "a", "--trigger", "hourly"] + at, "not both"),
      (["skip", run, "--step", "a", "--workspace", UUID().uuidString], "--workspace"),
      (["skip", "job"] + at, "--trigger"),
      (["skip", "job"], "--step"),
      (["skip", "job", "--trigger", "hourly", "--at", "2027-01-15T09:00:00"], "offset"),
      (["run", "job", "--param", "n=1", "--param", "n=2"], "twice"),
      (["run", "job", "--param", "n"], "<name>=<value>"),
      (["log", run, "--attempt", "1"], "--step"),
    ] {
      failure(
        ControlProcess.orbWithoutServer(
          ["job"] + args, env: ["ORBE_JOB_WORKSPACE": UUID().uuidString]),
        code: 2, message: message, "job \(args)")
    }
  }
}
