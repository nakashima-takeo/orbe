import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {

  func renderWorkspaceCreateSnapshots(dir: URL) throws {
    let stage = NSSize(width: 640, height: 520)
    func write(_ name: String, _ model: WorkspaceCreateModel) throws {
      try writePNG(
        ZStack {
          BackgroundGlow()
          WorkspaceCreateOverlay(model: model)
        }.frame(width: stage.width, height: stage.height),
        size: stage, name: name, dir: dir)
    }

    let home = NSHomeDirectory()
    let follow = WorkspaceCreateModel(path: "~/dev/orb")
    follow.suggestions = [
      FolderSuggestion(name: "orbe", fullPath: "\(home)/dev/orbe", isRepo: true),
      FolderSuggestion(name: "orbe-agent", fullPath: "\(home)/dev/orbe-agent", isRepo: true),
      FolderSuggestion(name: "orbe-mobile", fullPath: "\(home)/dev/orbe-mobile", isRepo: false),
    ]
    try write("workspacecreate_follow.png", follow)

    let unlinked = WorkspaceCreateModel(path: "~")
    unlinked.setName("my-workspace")
    try write("workspacecreate_unlinked.png", unlinked)

    try write(
      "workspacecreate_seeded_long.png",
      WorkspaceCreateModel(path: "~", name: "very-long-workspace-name-that-overflows-the-field"))

    let repoURL = "https://github.com/you/repo.git"
    func cloneModel() -> WorkspaceCreateModel {
      let model = WorkspaceCreateModel(path: "~")
      model.setSource(.clone)
      model.setCloneURL(repoURL)
      return model
    }

    try write("workspacecreate_clone.png", cloneModel())

    let cloneEmpty = WorkspaceCreateModel(path: "~")
    cloneEmpty.setSource(.clone)
    try write("workspacecreate_clone_empty.png", cloneEmpty)

    let cloneUnlinked = cloneModel()
    cloneUnlinked.setName("my-fork")
    try write("workspacecreate_clone_unlinked.png", cloneUnlinked)

    let cloneWaiting = cloneModel()
    cloneWaiting.onClone = { _, _, _ in }
    cloneWaiting.submit()
    try write("workspacecreate_clone_waiting.png", cloneWaiting)

    let cloneError = cloneModel()
    cloneError.onClone = { _, _, done in
      done(.reason("fatal: repository '\(repoURL)' not found"))
    }
    cloneError.submit()
    try write("workspacecreate_clone_error.png", cloneError)
  }
}
