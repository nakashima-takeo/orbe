import Foundation
import os

struct JobRunFolders: Sendable {
  let base: URL

  func artifacts(of run: UUID) -> URL {
    folder(of: run).appendingPathComponent("artifacts", isDirectory: true)
  }

  func newOutputFile(of run: UUID) -> URL {
    folder(of: run).appendingPathComponent("output-\(UUID().uuidString).json")
  }

  func groupRecord(_ group: pid_t, of run: UUID) -> ProcessGroupRecord {
    ProcessGroupRecord(file: folder(of: run).appendingPathComponent("group-\(group)"))
  }

  private func folder(of run: UUID) -> URL {
    base.appendingPathComponent(run.uuidString, isDirectory: true)
  }

  func leftovers(keeping runs: Set<UUID>) -> [UUID] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
    return names.compactMap { UUID(canonical: $0) }.filter { !runs.contains($0) }
  }

  func remove(_ runs: [UUID]) {
    guard !runs.isEmpty else { return }
    let folders = runs.map(folder)
    DispatchQueue.global(qos: .utility).async {
      for folder in folders where FileManager.default.fileExists(atPath: folder.path) {
        do { try FileManager.default.removeItem(at: folder) } catch {
          Log.jobs.warning(
            """
            failed to delete run \(folder.lastPathComponent, privacy: .public) \
            (\(folder.path, privacy: .private)): \(Log.errorSummary(error), privacy: .public) \
            (\(String(describing: error), privacy: .private))
            """)
        }
      }
    }
  }
}
