import Foundation

/// 実行と、監視コマンドの 1 回の確認ごとのフォルダ（`runs/<ID>`）。
/// 成果物（`artifacts`）と、JSON の結果と、動いているプロセスグループの記録を置く。
struct JobRunFolders: Sendable {
  let base: URL

  func artifacts(of run: UUID) -> URL {
    folder(of: run).appendingPathComponent("artifacts", isDirectory: true)
  }

  /// コマンドが JSON の結果を書くファイル。ステップの ID を名前に使うと、大文字と小文字だけが違う ID のファイルが重なるので、毎回変える。
  func newOutputFile(of run: UUID) -> URL {
    folder(of: run).appendingPathComponent("output-\(UUID().uuidString).json")
  }

  /// 番号が `group` のプロセスグループの記録。Orbe が先に終わって残った記録は、次の起動で、グループが空だと確かめたら消す。
  /// 確かめられなかった記録は、`run` のフォルダごと消す。
  func groupRecord(_ group: pid_t, of run: UUID) -> ProcessGroupRecord {
    ProcessGroupRecord(file: folder(of: run).appendingPathComponent("group-\(group)"))
  }

  private func folder(of run: UUID) -> URL {
    base.appendingPathComponent(run.uuidString, isDirectory: true)
  }

  /// `runs` に無い ID のフォルダ。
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
