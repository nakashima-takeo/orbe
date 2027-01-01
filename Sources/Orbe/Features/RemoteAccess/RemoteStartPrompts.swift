import Foundation
import os

struct RemoteStartPrompts {
  static let folderName = "remote-starts"

  private let folder: URL

  init(directory: URL) {
    folder = directory.appendingPathComponent(Self.folderName, isDirectory: true)
  }

  func save(_ prompt: String, of startId: UUID) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try PrivateFile.write(Data(prompt.utf8), to: file(startId.uuidString))
  }

  func read(_ startId: UUID) throws -> String {
    try String(contentsOf: file(startId.uuidString), encoding: .utf8)
  }

  func removeAll(except startIds: Set<UUID>) {
    let kept = Set(startIds.map(\.uuidString))
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in names where !kept.contains(name) {
      do { try FileManager.default.removeItem(at: file(name)) } catch {
        Log.remote.error(
          """
          cannot remove a prompt: \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
      }
    }
  }

  private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
}
