import Foundation

@testable import Orbe

extension DesignSceneFixtures {

  static func worktreePaletteRefreshModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel(from: .staleSample)
    enterStaleBranch(model)
    return model
  }

  static func worktreePaletteRefreshUpdatingModel() -> WorktreePaletteModel {
    let model = worktreePaletteRefreshModel()
    model.refresh?.beginUpdating()
    return model
  }

  static func worktreePaletteRefreshFailedModel() -> WorktreePaletteModel {
    let model = worktreePaletteRefreshModel()
    model.refresh?.beginUpdating()
    model.refresh?.fail(.fetch(.reason("fatal: unable to access 'origin': Could not resolve host")))
    return model
  }

  static func enterStaleBranch(_ model: WorktreePaletteModel) {
    for (index, item) in model.items.enumerated() {
      guard case .branch(let branch) = item.kind, branch.name == "release/0.9",
        let sync = branch.sync
      else { continue }
      model.select(index)
      model.enterRefresh(sync: sync, relativeDate: branch.relativeDate ?? "")
      return
    }
  }
}
