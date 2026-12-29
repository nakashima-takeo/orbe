import Foundation

extension HarnessStreamModel {
  func refreshWorkingLocation() {
    let cwd = resolvedCwdPath()
    fileReferenceStore.invalidate()
    let hasFolder = FileManager.default.fileExists(atPath: cwd)
    fileReferenceScope = HarnessFileReferenceScope(
      cwd: cwd, worktreeRoot: hasFolder ? GitWorktreeRoot.root(of: cwd) : "",
      revision: fileReferenceScope.revision &+ 1)
    let next =
      if let preview = previewSource {
        preview.workingLocation
      } else {
        HarnessWorkingLocation.resolve(cwd: cwd)
      }
    guard next != workingLocation else { return }
    workingLocation = next
  }
}
