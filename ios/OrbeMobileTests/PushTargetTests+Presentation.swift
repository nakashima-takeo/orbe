import Foundation
import Testing

@testable import OrbeMobile

extension PushTargetTests {
  @Test("同一前面世代で新通知を提示した直後に旧通知スナップショットが返っても保留破棄や誤消去をせず、不要な即時再照合も行わない")
  func keepsPresentedNotificationAcrossStaleDeliveredSnapshot() throws {
    let old = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let pending = target(.request("r-1", tab: 1))
    let ongoing = target(.done(1, at: Date(timeIntervalSince1970: 6)))
    let current = [mac(.done(message: "回答"), at: 6)]
    var checks = foreground(current)
    let first = try checks.nextCheck()

    checks.willPresent("req", target: pending, in: current)
    checks.willPresent("tab-1", target: ongoing, in: current)
    #expect(checks.finish(first, delivered: ["req": old, "tab-1": old], in: current).isEmpty)
    #expect(checks.begin() == nil)

    let unrelated = [mac(.done(message: "回答"), at: 6, requests: ["r-2"])]
    #expect(try checks.reconcile(["req": old, "tab-1": old], in: unrelated).isEmpty)
    #expect(checks.begin() == nil)

    let reflected = [mac(.done(message: "回答"), at: 6, requests: ["r-1", "r-2"])]
    #expect(try checks.reconcile(["req": pending, "tab-1": ongoing], in: reflected).isEmpty)

    let replacement = target(.waiting(1))
    checks.willPresent("tab-1", target: replacement, in: reflected)
    #expect(try checks.reconcile(["tab-1": ongoing], in: [mac(.idle, at: 6)]).isEmpty)
    #expect(try checks.reconcile(["tab-1": replacement], in: [mac(.waiting, at: 7)]).isEmpty)
    #expect(try checks.reconcile(["tab-1": replacement], in: [mac(.working, at: 8)]) == ["tab-1"])
  }

  @Test("背面からの前面復帰後と、同一前面世代で新通知自体が終了した後は通知を消去する")
  func removesAfterGenerationChangeOrNewNotificationEnd() throws {
    let old = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let ongoing = target(.done(1, at: Date(timeIntervalSince1970: 6)))
    let pending = target(.request("r-1", tab: 1))
    let current = [mac(.done(message: "回答"), at: 6)]
    var checks = foreground(current)
    _ = try checks.reconcile([:], in: current)

    checks.willPresent("tab-1", target: ongoing, in: current)
    checks.willPresent("req", target: pending, in: current)
    let stale = ["tab-1": old, "req": old]
    #expect(
      try checks.reconcile(stale, in: [mac(.done(message: "回答"), at: 6, requests: ["r-2"])])
        .isEmpty)

    #expect(try checks.reconcile(stale, in: [mac(.idle, at: 6)]) == ["tab-1"])

    checks.setForeground((isActive: false, generation: 1))
    checks.setForeground((isActive: true, generation: 1))
    #expect(try checks.reconcile(["req": old], in: [mac(.idle, at: 6)]) == ["req"])
  }

  @Test("前面受信が処理中の識別子は照合で誤消去せず、完了後にだけ再照合する", arguments: [false, true])
  func defersInFlightIdentifierUntilPresentationCompletes(presentedNew: Bool) throws {
    let old = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let next = target(.done(1, at: Date(timeIntervalSince1970: 6)))
    let current = [mac(.done(message: "回答"), at: 6)]
    var checks = foreground(current)
    let first = try checks.nextCheck()
    let delivered = ["tab-1": old, "other": target(.done(2))]

    #expect(
      checks.finish(first, delivered: delivered, in: current, inFlight: ["tab-1"]) == ["other"])
    #expect(checks.begin(inFlight: ["tab-1"]) == nil)

    if presentedNew {
      checks.willPresent("tab-1", target: next, in: current)
    }
    let started = checks.begin(inFlight: [])
    let recheck = try #require(started)
    #expect(recheck.scope == .identifiers(["tab-1"]))
    let ended = checks.finish(recheck, delivered: ["tab-1": old], in: current, inFlight: [])
    #expect(ended == (presentedNew ? [] : ["tab-1"]))
    #expect(checks.begin(inFlight: []) == nil)
  }

  @Test("複数識別子が処理中で衝突した場合は完了した識別子だけ先に再照合し、残りは完了後に再照合する")
  func rechecksCompletedCollidedIdentifiersIndividually() throws {
    let ended1 = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let ended2 = target(.done(2, at: Date(timeIntervalSince1970: 5)))
    let current = [mac(.done(message: "回答"), at: 6)]
    var checks = foreground(current)
    let first = try checks.nextCheck()
    let delivered = ["tab-1": ended1, "tab-2": ended2]

    #expect(
      checks.finish(first, delivered: delivered, in: current, inFlight: ["tab-1", "tab-2"])
        .isEmpty)
    #expect(checks.begin(inFlight: ["tab-1", "tab-2"]) == nil)

    let nextSecond = checks.begin(inFlight: ["tab-1"])
    let second = try #require(nextSecond)
    #expect(second.scope == .identifiers(["tab-2"]))
    #expect(
      checks.finish(
        second, delivered: ["tab-2": ended2, "other": target(.done(3))], in: current,
        inFlight: ["tab-1"]
      ) == ["tab-2"])
    #expect(checks.begin(inFlight: ["tab-1"]) == nil)

    let nextThird = checks.begin(inFlight: [])
    let third = try #require(nextThird)
    #expect(third.scope == .identifiers(["tab-1"]))
    #expect(
      checks.finish(third, delivered: ["tab-1": ended1], in: current, inFlight: []) == ["tab-1"])
    #expect(checks.begin(inFlight: []) == nil)
  }

  @Test("新規提示通知が通知センター反映前に終了した場合も消去し、保留中や不明通知は消去しない")
  func removesUnreflectedNewPresentationWhenEnded() throws {
    let ongoing = target(.done(1, at: Date(timeIntervalSince1970: 6)))
    let pending = target(.request("r-1", tab: 1))
    let current = [mac(.done(message: "回答"), at: 6)]
    var checks = foreground(current)
    _ = try checks.reconcile([:], in: current)

    checks.willPresent("tab-1", target: ongoing, in: current)
    checks.willPresent("req", target: pending, in: current)
    checks.willPresent("unknown", target: nil, in: current)

    let unchanged = [mac(.done(message: "回答"), at: 6, requests: ["r-2"])]
    #expect(try checks.reconcile([:], in: unchanged).isEmpty)
    #expect(try checks.reconcile([:], in: [mac(.idle, at: 6)]) == ["tab-1"])
    #expect(try checks.reconcile([:], in: [mac(.idle, at: 6, requests: ["r-3"])]).isEmpty)
  }

  @Test(
    "未反映の新規提示通知に同一識別子の次通知が処理中で衝突した場合は完了後に再照合する",
    arguments: [false, true])
  func rechecksUnreflectedNewPresentationAfterInFlightCollision(presentedNew: Bool) throws {
    let ongoing = target(.done(1, at: Date(timeIntervalSince1970: 6)))
    let next = target(.done(1, at: Date(timeIntervalSince1970: 7)))
    let current = [mac(.done(message: "回答"), at: 6)]
    var checks = foreground(current)
    _ = try checks.reconcile([:], in: current)

    checks.willPresent("tab-1", target: ongoing, in: current)
    let read = [mac(.idle, at: 6)]
    checks.update(read)
    let first = try checks.nextCheck()

    #expect(checks.finish(first, delivered: [:], in: read, inFlight: ["tab-1"]).isEmpty)
    #expect(checks.begin(inFlight: ["tab-1"]) == nil)

    if presentedNew { checks.willPresent("tab-1", target: next, in: read) }
    let started = checks.begin(inFlight: [])
    let recheck = try #require(started)
    #expect(recheck.scope == .identifiers(["tab-1"]))
    let ended = checks.finish(recheck, delivered: [:], in: read, inFlight: [])
    #expect(ended == (presentedNew ? [] : ["tab-1"]))
    #expect(checks.begin(inFlight: []) == nil)
  }

  @Test("前面受信の復号が完了順と逆になっても到着順に確定し、最後の処理完了まで進行中を維持する")
  @MainActor func serializesPresentationsInArrivalOrder() async throws {
    let queue = PushPresentationQueue()
    let current = [mac(.done(message: "前の回答"), at: 5)]
    var checks = foreground(current)
    _ = try checks.reconcile([:], in: current)

    let firstNotice = target(.done(1, at: Date(timeIntervalSince1970: 5)))
    let secondNotice = target(.waiting(1))
    let (firstGate, releaseFirst) = AsyncStream.makeStream(of: Void.self)
    let (secondPrepared, markSecondPrepared) = AsyncStream.makeStream(of: Void.self)

    var committed: [PushTarget] = []
    var idleCount = 0

    let firstTask = queue.enqueue(
      "tab-1",
      prepare: {
        for await _ in firstGate { break }
        return firstNotice
      },
      commit: { target in
        committed.append(target)
        checks.willPresent("tab-1", target: target, in: current)
      },
      onIdle: { idleCount += 1 })

    let secondTask = queue.enqueue(
      "tab-1",
      prepare: {
        markSecondPrepared.finish()
        return secondNotice
      },
      commit: { target in
        committed.append(target)
        checks.willPresent("tab-1", target: target, in: current)
      },
      onIdle: { idleCount += 1 })

    for await _ in secondPrepared {}
    #expect(queue.inFlight == ["tab-1"])
    #expect(committed.isEmpty)
    #expect(idleCount == 0)

    releaseFirst.finish()
    await firstTask.value
    await secondTask.value

    #expect(queue.inFlight.isEmpty)
    #expect(committed == [firstNotice, secondNotice])
    #expect(idleCount == 1)

    let stale = ["tab-1": firstNotice]
    #expect(try checks.reconcile(stale, in: [mac(.idle, at: 5)]).isEmpty)
    #expect(try checks.reconcile(["tab-1": secondNotice], in: [mac(.waiting, at: 6)]).isEmpty)
    #expect(try checks.reconcile(["tab-1": secondNotice], in: [mac(.working, at: 7)]) == ["tab-1"])
  }
}
