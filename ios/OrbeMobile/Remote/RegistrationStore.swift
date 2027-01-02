import Foundation
import OrbeRemoteClient

struct RegistrationStore {
  struct Entry: Codable, Equatable {
    let id: Mac.ID
    let key: Data
    var mac: RegisteredMac?
    var reveals: RevealCount?
  }

  private let file: URL
  private(set) var entries: [Entry]

  init(folder: URL) {
    file = folder.appending(path: "registrations.json")
    entries =
      (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) }
      ?? []
  }

  subscript(mac: Mac.ID) -> Entry? { entries.first { $0.id == mac } }

  mutating func save(key: Data, for mac: Mac.ID) throws {
    let entry = self[mac]
    try write(replacing(Entry(id: mac, key: key, mac: entry?.mac, reveals: entry?.reveals)))
  }

  mutating func save(_ mac: RegisteredMac) throws {
    guard var entry = self[mac.id], entry.mac != mac else { return }
    entry.mac = mac
    try write(replacing(entry))
  }

  mutating func save(_ reveals: RevealCount, for mac: Mac.ID) throws {
    guard var entry = self[mac] else { throw CocoaError(.fileNoSuchFile) }
    entry.reveals = reveals
    try write(replacing(entry))
  }

  mutating func remove(_ mac: Mac.ID) throws { try write(entries.filter { $0.id != mac }) }

  private func replacing(_ entry: Entry) -> [Entry] {
    var entries = entries
    if let index = entries.firstIndex(where: { $0.id == entry.id }) {
      entries[index] = entry
    } else {
      entries.append(entry)
    }
    return entries
  }

  private mutating func write(_ entries: [Entry]) throws {
    var folder = file.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try folder.setResourceValues(values)
    try JSONEncoder().encode(entries).write(to: file, options: .atomic)
    self.entries = entries
  }
}
