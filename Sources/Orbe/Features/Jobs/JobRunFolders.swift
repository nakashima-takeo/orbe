import Foundation

/// 実行ごとの成果物のフォルダ（`runs/<実行の ID>/artifacts`）。
struct JobRunFolders: Sendable {
  let base: URL

  func artifacts(of run: UUID) -> URL {
    folder(of: run).appendingPathComponent("artifacts", isDirectory: true)
  }

  private func folder(of run: UUID) -> URL {
    base.appendingPathComponent(run.uuidString, isDirectory: true)
  }

  /// `runs` に無い実行のフォルダ。
  func leftovers(keeping runs: Set<UUID>) -> [UUID] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
    return names.compactMap { UUID(canonical: $0) }.filter { !runs.contains($0) }
  }

  /// 裏のスレッドで消す。消せなかったフォルダは、次の起動で `leftovers` に入る。
  func remove(_ runs: [UUID]) {
    guard !runs.isEmpty else { return }
    let folders = runs.map(folder)
    DispatchQueue.global(qos: .utility).async {
      for folder in folders where FileManager.default.fileExists(atPath: folder.path) {
        do { try FileManager.default.removeItem(at: folder) } catch {
          NSLog("%@", "[jobs] failed to delete \(folder.path): \(error)")
        }
      }
    }
  }
}
