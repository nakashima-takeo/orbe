import Foundation

final class TabIdSequence {
  static let validIds = 1...(1 << 53) - 1

  private struct Record: Codable {
    var last: Int
  }

  private let file: URL?
  private var last: Int

  init(file: URL?, continuing saved: WorkspacesFile?) {
    self.file = file
    let recorded = Self.recordedLast(in: file) ?? 0
    let highestSaved = saved?.workspaces.flatMap(\.tabs).compactMap(\.id).max() ?? 0
    last = max(recorded, highestSaved)
    if recorded < last { record() }
  }

  func next() -> Int {
    last += 1
    record()
    return last
  }

  func skip(past ids: [Int]) {
    let highest = ids.filter(Self.validIds.contains).max() ?? 0
    guard last < highest else { return }
    last = highest
    record()
  }

  private static func recordedLast(in file: URL?) -> Int? {
    guard let file, let data = try? Data(contentsOf: file),
      let record = try? JSONDecoder().decode(Record.self, from: data),
      validIds.contains(record.last)
    else { return nil }
    return record.last
  }

  private func record() {
    guard let file, let data = try? JSONEncoder().encode(Record(last: last)) else { return }
    try? data.write(to: file, options: .atomic)
  }
}
