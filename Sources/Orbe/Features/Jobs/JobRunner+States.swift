import Foundation
import OrbeJobCore
import os

extension JobRunner {
  private static let searchedPeriod: TimeInterval = 366 * 24 * 60 * 60

  func jobSummary() -> JobSummary? {
    readingJobs { JobSummary(try states().map(\.state)) } ?? nil
  }

  func listedJobs() -> [ListedJob] {
    readingJobs {
      let states = try states()
      let lastEnds = try store.lastRunEnds()
      let idle = states.filter { $0.state == .idle }.map(\.stored)
      let nextStarts = try nextStarts(of: idle.filter(\.hasSchedule).map(\.key))
      return states.map { stored, state in
        let isIdle = state == .idle
        return ListedJob(
          key: stored.key, name: stored.name ?? stored.key.id, state: state,
          nextStart: isIdle ? nextStarts[stored.key] : nil,
          lastEnd: isIdle ? lastEnds[stored.key] : nil)
      }.sorted()
    } ?? []
  }

  private func readingJobs<T>(_ body: () throws -> T) -> T? {
    guard phase == .ready else { return nil }
    do { return try body() } catch {
      Log.jobs.error(
        """
        failed to read the states of jobs: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      return nil
    }
  }

  private func states() throws -> [(stored: StoredJobState, state: JobState)] {
    let waits = Dictionary(conversationWaits.map { ($0.job, $0) }) { longest, _ in longest }
    let problems = Dictionary(grouping: eventTriggers.values, by: \.address.job)
      .mapValues { $0.flatMap(\.state.datedProblems) }
    let (held, running) = (earliest(heldSince), earliest(runningSince))
    return try store.jobStates().filter { hasWorkspace($0.key.workspace) }.map { stored in
      let state = JobState(
        isEnabled: stored.isEnabled, wait: waits[stored.key],
        problems: problems[stored.key] ?? [], heldSince: held[stored.key],
        runningSince: running[stored.key], failedAt: stored.failedAt)
      return (stored, state)
    }
  }

  private func earliest(_ times: [UUID: Date]) -> [JobKey: Date] {
    let ownTimes = times.compactMap { id, time in
      savedRuns[id].flatMap { $0.caller == nil ? ($0.job, time) : nil }
    }
    return Dictionary(ownTimes, uniquingKeysWith: min)
  }

  private func nextStarts(of jobs: [JobKey]) throws -> [JobKey: Date] {
    let time = currentTime()
    let starts = try schedules(of: jobs.compactMap { try store.job($0) }).compactMap { schedule in
      schedule.plan.nextStart(at: time, within: Self.searchedPeriod)
        .map { (schedule.address.job, $0) }
    }
    return Dictionary(starts, uniquingKeysWith: min)
  }
}
