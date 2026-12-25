import SwiftUI

struct WorktreePaletteOverlay: View {
  @Bindable var model: WorktreePaletteModel

  private let topAnchor: CGFloat = 54
  private let cardWidth: CGFloat = 768

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .top) {
        Scrim(strength: .strong)
          .contentShape(Rectangle())
          .onTapGesture { if !model.isBusy { model.onDismiss() } }
        WorktreePaletteCard(
          model: model,
          maxHeight: max(0, geo.size.height - topAnchor - Theme.Space.bar)
        )
        .frame(width: min(cardWidth, geo.size.width - Theme.Space.bar * 2))
        .padding(.top, topAnchor)
        .frame(maxWidth: .infinity, alignment: .top)
      }
    }
    .ignoresSafeArea()
    .overlay(
      MouseMovedDetector {
        model.inputModality = .pointer
        model.basePicker?.inputModality = .pointer
      })
  }
}

#if DEBUG
  #Preview("worktree パレット — sample") {
    let model = WorktreePaletteModel()
    model.setTargets(
      agents: [.cli(ResolvedAgent(command: "claude", source: .detected(path: "/usr/bin/claude")))],
      defaultCommand: "claude")
    model.setSource(.designSample)
    return ZStack {
      BackgroundGlow()
      WorktreePaletteOverlay(model: model)
    }
    .frame(width: 820, height: 620)
  }

  #Preview("worktree パレット — skeleton") {
    let model = WorktreePaletteModel()
    model.setTargets(
      agents: [.cli(ResolvedAgent(command: "claude", source: .detected(path: "/usr/bin/claude")))],
      defaultCommand: "claude")
    return ZStack {
      BackgroundGlow()
      WorktreePaletteOverlay(model: model)
    }
    .frame(width: 820, height: 620)
  }
#endif
