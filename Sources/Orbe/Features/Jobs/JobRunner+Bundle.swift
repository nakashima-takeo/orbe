import Foundation
import OrbeJobCore

struct ImportedBundle: Equatable {
  struct Item: Equatable {
    let id: String
    let version: Int
    let isAdded: Bool
  }

  let calendars: [Item]
  let resources: [Item]
  let jobs: [Item]
  let warnings: [JobDefinitionIssue]
}

struct JobBundleConflict: Error, Equatable {
  let items: [String]
}

extension JobRunner {
  func exportBundle(of workspace: UUID) throws -> JSONValue {
    let jobs = try jobs(in: .workspace(workspace))
    let definitions = jobs.compactMap { try? $0.definition.get() }
    let calendars = Set(definitions.flatMap(\.calendars))
    let resources = Set(definitions.flatMap(\.allResources))
    return JobBundle.document(
      calendars: try store.calendars().filter { calendars.contains($0.id) }.map(\.document),
      resources: try store.resources().filter { resources.contains($0.name) }.map {
        ($0.name, $0.capacity)
      },
      jobs: jobs.map { ($0.isEnabled, $0.document) })
  }

  func importBundle(_ bundle: JobBundle, into workspace: UUID) throws -> ImportedBundle {
    let result = try register { time in
      try requireWorkspace(workspace)
      let registered = try registeredVersions(of: bundle, in: workspace)
      let jobs = bundle.jobs.filter { registered.jobs[$0.definition.id] == nil }
      let warnings = try checkAdded(jobs, of: bundle, in: workspace)
      let added = try store.add(
        calendars: bundle.calendars.filter { registered.calendars[$0.id] == nil },
        resources: bundle.resources.filter { registered.resources[$0.name] == nil },
        jobs: jobs, to: workspace, now: time)
      return ImportedBundle(
        calendars: Self.items(bundle.calendars.map(\.id), registered.calendars, added.calendars),
        resources: Self.items(bundle.resources.map(\.name), registered.resources, added.resources),
        jobs: Self.items(bundle.jobs.map(\.definition.id), registered.jobs, added.jobs),
        warnings: warnings)
    }
    advance()
    return result
  }

  private func registeredVersions(
    of bundle: JobBundle, in workspace: UUID
  ) throws -> BundleVersions {
    var versions = BundleVersions()
    var conflicts: [String] = []
    func compare(_ name: String, _ version: Int, _ isSame: Bool) -> Int? {
      if !isSame { conflicts.append("\(name): the current version is \(version)") }
      return isSame ? version : nil
    }
    for stored in try store.calendars() {
      guard let given = bundle.calendars.first(where: { $0.id == stored.id }) else { continue }
      versions.calendars[stored.id] = compare(
        "calendar \"\(stored.id)\"", stored.version, stored.definition == .success(given))
    }
    for stored in try store.resources() {
      guard let given = bundle.resources.first(where: { $0.name == stored.name }) else { continue }
      versions.resources[stored.name] = compare(
        "resource \"\(stored.name)\"", stored.version, stored.capacity == given.capacity)
    }
    for stored in try store.jobs() where stored.key.workspace == workspace {
      let id = stored.key.id
      guard let given = bundle.jobs.first(where: { $0.definition.id == id }) else { continue }
      versions.jobs[id] = compare(
        "job \"\(id)\"", stored.version, stored.definition == .success(given.definition))
    }
    guard conflicts.isEmpty else { throw JobBundleConflict(items: conflicts) }
    return versions
  }

  private func checkAdded(
    _ jobs: [JobBundle.Job], of bundle: JobBundle, in workspace: UUID
  ) throws -> [JobDefinitionIssue] {
    let checks = zip(
      jobs,
      try check(
        jobs.map(\.definition), in: workspace, with: bundle.calendars.map(\.id),
        bundle.resources.map(\.name)))
    let issues = checks.flatMap { job, check in check.issues.map { $0.inside(job.place) } }
    guard issues.isEmpty else { throw JobDefinitionError(issues: issues) }
    return checks.flatMap { job, check in check.warnings.map { $0.inside(job.place) } }
  }

  private static func items(
    _ ids: [String], _ registered: [String: Int], _ added: [String: Int]
  ) -> [ImportedBundle.Item] {
    ids.compactMap { id in
      (registered[id] ?? added[id]).map {
        ImportedBundle.Item(id: id, version: $0, isAdded: registered[id] == nil)
      }
    }
  }
}

extension StoredCalendar {
  var document: JSONValue { .stored(json) }
}

extension StoredJob {
  var document: JSONValue { .stored(json) }
}

extension JSONValue {
  fileprivate static func stored(_ json: String) -> JSONValue {
    (try? JSONValue(json: Data(json.utf8))) ?? .string(json)
  }
}
