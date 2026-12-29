import XCTest

@testable import Orbe

final class ScmAutoFetchRulesTests: OrbeTestCase {
  private let start = Date(timeIntervalSinceReferenceDate: 0)
  private let interval = ScmAutoFetchRules.interval

  private func wanted() -> ScmAutoFetchRules {
    var rules = ScmAutoFetchRules(isAppActive: true)
    rules.isWanted = true
    return rules
  }

  private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

  private func blocked(refs: [String: String] = ["refs/remotes/origin/main": "a"])
    -> ScmAutoFetchRules
  {
    var rules = wanted()
    rules.backgroundDidStart()
    rules.backgroundDidFinish(.authentication, at: start)
    rules.refsAtBlockWereRead(refs, block: rules.blocks)
    return rules
  }

  func testItFiresAnIntervalAfterTheLastFetchEnded() {
    var rules = wanted()
    XCTAssertEqual(rules.delay(at: start), 0)
    rules.backgroundDidStart()
    rules.backgroundDidFinish(nil, at: start)
    XCTAssertEqual(rules.delay(at: at(60)), interval - 60)
    XCTAssertEqual(rules.delay(at: at(interval + 30)), 0, "過ぎていればすぐ")
  }

  func testItDoesNotFireWhileUnwantedInTheBackgroundOrBusy() {
    var rules = wanted()
    rules.isWanted = false
    XCTAssertNil(rules.delay(at: start), "欲しがる面が無い")
    rules = wanted()
    rules.isAppActive = false
    XCTAssertNil(rules.delay(at: start), "Orbe が背後")
    rules = wanted()
    rules.backgroundDidStart()
    XCTAssertNil(rules.delay(at: start), "裏の fetch が走っている")
    rules = wanted()
    rules.humanWillStart()
    XCTAssertNil(rules.delay(at: start), "人のネット操作がある")
    rules.humanDidFinish()
    XCTAssertEqual(rules.delay(at: start), 0, "人の操作が終われば撃てる")
  }

  func testAFailedBackgroundFetchWaitsForTheNextPeriodAndAStoppedOneKeepsTheTime() {
    var rules = wanted()
    rules.backgroundDidStart()
    rules.backgroundDidFinish(.reason("timed out"), at: start)
    XCTAssertEqual(rules.delay(at: start), interval, "落ちた終わりから数える")

    rules.backgroundDidStart()
    rules.backgroundDidFinish(.cancelled, at: at(100))
    XCTAssertEqual(rules.delay(at: at(100)), interval - 100, "止めた時刻からは数えない")
  }

  func testAnAuthenticationFailureStopsItUntilAStepTalksToTheRemote() {
    for failure in [GitWriteFailure.authentication, .unknownHostKey] {
      var rules = wanted()
      rules.backgroundDidStart()
      rules.backgroundDidFinish(failure, at: start)
      XCTAssertNil(rules.delay(at: at(interval * 10)), "\(failure)")
    }
    let unblocking: [(SourceControl.NetworkStep, GitWriteFailure?)] = [
      (.push, nil), (.pull, nil), (.fetch, nil), (.pull, .conflicted(.merge)),
      (.push, .pushRejected), (.push, .remoteRefused("main [remote rejected] (protected)")),
    ]
    for (step, failure) in unblocking {
      var rules = blocked()
      rules.networkStepDidFinish(step, failure, at: at(10))
      XCTAssertFalse(rules.isBlocked, "\(step) \(String(describing: failure))")
    }
    let keeping: [(SourceControl.NetworkStep, GitWriteFailure?)] = [
      (.pull, .authentication), (.push, .unknownHostKey), (.fetch, .cancelled),
      (.pull, .reason("Could not resolve host: example.invalid")),
      (.push, .noPushDestination),
    ]
    for (step, failure) in keeping {
      var rules = blocked()
      rules.networkStepDidFinish(step, failure, at: at(10))
      XCTAssertTrue(rules.isBlocked, "\(step) \(String(describing: failure))")
    }
  }

  func testOnlyAStepThatBringsTheRemoteRefsInRestartsTheInterval() {
    var rules = wanted()
    rules.networkStepDidFinish(.push, nil, at: at(10))
    XCTAssertEqual(rules.delay(at: at(10)), 0, "push は時刻を進めない")
    rules.networkStepDidFinish(.push, .remoteRefused("x"), at: at(10))
    XCTAssertEqual(rules.delay(at: at(10)), 0)
    rules.networkStepDidFinish(.fetch, nil, at: at(10))
    XCTAssertEqual(rules.delay(at: at(10)), interval)
    rules.networkStepDidFinish(.pull, .conflicted(.rebase), at: at(20))
    XCTAssertEqual(rules.delay(at: at(20)), interval, "競合で止まったプルも取り込んでいる")
    rules.networkStepDidFinish(.pull, nil, at: at(30))
    XCTAssertEqual(rules.delay(at: at(30)), interval, "通ったプルも取り込んでいる")
    rules.networkStepDidFinish(.push, .reason("x"), at: at(31))
    XCTAssertEqual(rules.delay(at: at(31)), interval - 1, "後の push が落ちても、プルの終わりから数える")
  }

  func testAMoveOfTheRemoteRefsWhileStoppedUnblocks() {
    var rules = blocked(refs: ["refs/remotes/origin/main": "a"])
    XCTAssertFalse(rules.refsWereRead(["refs/remotes/origin/main": "a"], block: rules.blocks))
    XCTAssertTrue(rules.isBlocked, "値が同じなら止まったまま")
    XCTAssertTrue(rules.refsWereRead(["refs/remotes/origin/main": "b"], block: rules.blocks))
    XCTAssertFalse(rules.isBlocked)
    XCTAssertEqual(rules.delay(at: at(1)), 0, "解けたらすぐ撃てる（時刻は進めない）")

    var unread = wanted()
    unread.backgroundDidStart()
    unread.backgroundDidFinish(.authentication, at: start)
    XCTAssertFalse(unread.refsWereRead(["refs/remotes/origin/main": "b"], block: unread.blocks))
    XCTAssertTrue(unread.isBlocked, "止まった時点の値を読む前は比べない")

    var stale = blocked(refs: ["refs/remotes/origin/main": "a"])
    let earlier = stale.blocks
    stale.networkStepDidFinish(.fetch, nil, at: at(1))
    stale.backgroundDidStart()
    stale.backgroundDidFinish(.authentication, at: at(2))
    stale.refsAtBlockWereRead(["refs/remotes/origin/main": "c"], block: earlier)
    XCTAssertFalse(
      stale.refsWereRead(["refs/remotes/origin/main": "d"], block: stale.blocks),
      "前の止まりのときに読んだ値は基準にしない")
    stale.refsAtBlockWereRead(["refs/remotes/origin/main": "c"], block: stale.blocks)
    XCTAssertFalse(stale.refsWereRead(["refs/remotes/origin/main": "d"], block: earlier))
    XCTAssertTrue(stale.isBlocked, "前の止まりの間に読み始めた値では解けない")
  }
}
