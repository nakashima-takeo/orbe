import SwiftUI

// worktree パレットのフッターの部品。busy 表示は一覧と最新化が共有し、↵ の説明は一覧
// （`PaletteActionLine`）と最新化（`LaunchLine`）で描き方が分かれる。

/// フッターの busy 表示（作成中・最新化中・リモートのブランチの確かめ待ち・Issue・PR のブランチの確かめ待ち）。左端の `↵` を出さず、gh「読み込み中…」行と同語彙の
/// working スピナ＋muted ラベルのみ。
struct WorktreePaletteBusyLabel: View {
  let text: String

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      StatusGlyphView(kind: .working, size: 10)
      Text(text).foregroundStyle(Color.theme.textMuted)
    }
    .font(Font.theme.meta)
  }
}

/// 最新化画面のフッターの実行説明。`↵ <target> <前置> <agent> を新しいタブで起動` の骨を 1 つの Text に
/// 連結して単位で truncate する（狭幅で個々に折り返して崩れるのを防ぐ）。
struct WorktreePaletteLaunchLine: View {
  let target: String
  let preposition: L10nKey
  let agent: String
  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    (Text("↵ ").foregroundStyle(Color.theme.textMuted)
      + fontResolver.text(target, base: Theme.Typography.meta)
      .foregroundStyle(Color.theme.textPrimary)
      + Text(" " + l10n.string(preposition) + " ").foregroundStyle(Color.theme.textMuted)
      + Text(agent).foregroundStyle(Color.theme.accentPrimary)
      + Text(" " + l10n.string(.worktreePaletteLaunchSuffix)).foregroundStyle(Color.theme.textMuted))
      .font(Font.theme.meta)
      .lineLimit(1)
      .truncationMode(.tail)
  }
}

/// 一覧と掃除が共有するフッター。左に起動先（⇥ で巡回・クリックで選択）、中央に今の画面で ↵（掃除では ⌘↵）が
/// 何をするか、右に esc。作成中と、預かった作成がリモートのブランチを待つ間と、預かった Issue・PR の行き先が決まるまでは
/// busy 表示にし、効かない esc と ⇥ を出さない。一覧の失敗は赤。
struct WorktreePaletteFooter: View {
  @Bindable var model: WorktreePaletteModel
  @Environment(\.localization) private var l10n

  var body: some View {
    WorktreePaletteFooterLayout(spacing: 10) {
      targets
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(width: Theme.Stroke.hairline, height: 14)
      center
        .font(Font.theme.meta)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      if !model.isLocked {
        cleanActionButton
        escape
          .layoutPriority(2)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, Theme.Space.step)
  }

  /// 起動先のボタン。既定の agent には点の印を付ける。
  private var targets: some View {
    HStack(spacing: 3) {
      Text(l10n.string(.worktreePaletteTargetLabel) + ":")
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .padding(.trailing, 3)
      ForEach(Array(model.targets.enumerated()), id: \.offset) { index, target in
        WorktreePaletteTargetButton(
          title: target.name, isDefault: target == model.defaultTarget,
          selected: index == model.selectedTargetIndex
        ) {
          model.focusList()
          model.chooseTarget(at: index)
        }
      }
      if !model.isLocked {
        Text("⇥")
          .font(Font.theme.sectionLabel)
          .foregroundStyle(Color.theme.textMuted)
          .padding(.leading, 3)
      }
    }
    .fixedSize()
  }

  @ViewBuilder private var center: some View {
    if model.isPreparing {
      WorktreePaletteBusyLabel(text: l10n.string(.worktreePalettePreparing))
    } else if model.isAwaitingRemoteBranches {
      WorktreePaletteBusyLabel(text: l10n.string(.worktreePaletteCheckingRemote))
    } else if model.isAwaitingItemBranch {
      WorktreePaletteBusyLabel(text: l10n.string(.worktreePaletteCheckingBranch))
    } else if model.mode != .clean, let error = model.errorMessage {
      Text(error).foregroundStyle(Color.theme.danger)
    } else if model.activePane == .rail {
      PaletteActionLine(
        key: nil, template: l10n.string(.worktreePaletteRailExec),
        slots: [.plain("↑↓"), .emphasis("→ / ↵")])
    } else if case .filter = model.activePane {
      PaletteActionLine(
        key: nil, template: l10n.string(.worktreePaletteFilterExec),
        slots: [.plain("←→"), .emphasis("space / ↵"), .plain("↓")])
    } else if model.mode == .clean {
      WorktreeCleanFooterCenter(model: model.clean)
    } else if case .unavailable(let reason)? = model.selectedItemPlan {
      Text(l10n.format(.worktreePaletteCannotOpen, reason.text(l10n, short: true)))
        .foregroundStyle(Color.theme.textMuted)
    } else if let item = model.selectedItem {
      let line = line(item)
      PaletteActionLine(key: "↵", template: line.template, slots: line.slots)
    } else {
      Text(l10n.string(.worktreePaletteNoCandidates)).foregroundStyle(Color.theme.textMuted)
    }
  }

  @ViewBuilder private var cleanActionButton: some View {
    if model.mode == .clean {
      switch model.clean.phase {
      case .selecting:
        WorktreeCleanActionButton(
          key: model.activePane == .list && model.clean.canExecute ? "⌘↵" : nil,
          label: WorktreeCleanFooterCenter.executeLabel(model: model.clean, l10n: l10n),
          enabled: model.clean.canExecute
        ) {
          model.focusList()
          model.executeClean()
        }
        .layoutPriority(1)
      case .failed:
        WorktreeCleanActionButton(
          key: "↵", label: l10n.string(.worktreeCleanRetryAll), enabled: true
        ) {
          model.confirmClean()
        }
        .layoutPriority(1)
      case .deleting:
        EmptyView()
      }
    }
  }

  @ViewBuilder private var escape: some View {
    if model.mode == .clean, model.clean.phase == .deleting {
      WorktreeCleanCancelButton(label: l10n.string(.worktreeCleanCancelHint)) {
        model.exitOrCancelClean()
      }
    } else {
      PaletteKeyHint(key: "esc", label: l10n.string(.worktreePaletteHintClose))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
    }
  }

  /// 選択行の ↵ の説明。
  private func line(_ item: WorktreePaletteItem) -> (
    template: String, slots: [PaletteActionLine.Slot]
  ) {
    let agent = PaletteActionLine.Slot.accent(model.selectedTargetName)
    let base = model.selectedBaseName
    switch item.kind {
    case .directory(let path):
      return (
        l10n.string(.worktreePaletteEnterOpen),
        [.emphasis((path as NSString).abbreviatingWithTildeInPath), agent]
      )
    case .main(let main):
      return (
        l10n.string(.worktreePaletteEnterMain),
        [.emphasis(main.branch ?? (main.path as NSString).lastPathComponent), agent]
      )
    case .quickCreate:
      guard let base else { return (l10n.string(.worktreePaletteEnterPickBase), []) }
      return (l10n.string(.worktreePaletteEnterQuickCreate), [agent, .emphasis(base)])
    case .create(let name):
      guard let base else { return (l10n.string(.worktreePaletteEnterPickBase), []) }
      return (l10n.string(.worktreePaletteEnterCreate), [.emphasis(name), agent, .emphasis(base)])
    case .branch(let branch):
      let key: L10nKey =
        switch branch.tier {
        case .unoccupied: .worktreePaletteEnterResume
        case .notCheckedOut: .worktreePaletteEnterCheckout
        case .occupied: .worktreePaletteEnterOpen
        }
      return (l10n.string(key), [.emphasis(branch.name), agent])
    case .issue(let issue):
      guard case .create(let name)? = model.selectedItemPlan else {
        let name = WorktreeBranchPlanner.issueBranchName(issue.number)
        return (l10n.string(.worktreePaletteEnterCheckout), [.emphasis(name), agent])
      }
      guard let base else { return (l10n.string(.worktreePaletteEnterPickBase), []) }
      return (l10n.string(.worktreePaletteEnterCreate), [.emphasis(name), agent, .emphasis(base)])
    case .pullRequest(let pullRequest, _):
      return (
        l10n.string(.worktreePaletteEnterPullRequest),
        [
          .emphasis("#\(pullRequest.number)"), .plain(pullRequest.pullRequest?.headRefName ?? ""),
          agent,
        ]
      )
    }
  }
}

/// 起動先のボタン（名前の長さ）。選択中は accent の淡塗りと枠。フォーカスは取らない——クリックで入力欄からフォーカスを
/// 奪わず、キーはいつも入力欄（掃除ではカード）が受ける。
struct WorktreePaletteTargetButton: View {
  let title: String
  /// 既定の agent（点の印を付ける）。
  let isDefault: Bool
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if isDefault {
          Circle().fill(Color.theme.accentBright).frame(width: 4, height: 4)
        }
        Text(title)
          .font(Font.theme.paneRow)
          .foregroundStyle(selected ? Color.theme.textPrimary : Color.theme.textMuted)
          .lineLimit(1)
          .fixedSize()
      }
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background(
        RoundedRectangle(cornerRadius: 5).fill(selected ? Color.theme.tintAccent : .clear)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 5)
          .strokeBorder(
            selected ? Color.theme.accentPrimary.opacity(0.45) : .clear,
            lineWidth: Theme.Stroke.hairline)
      )
      .contentShape(RoundedRectangle(cornerRadius: 5))
    }
    .buttonStyle(.plain)
    .focusable(false)
  }
}

/// 掃除の実行・失敗分再試行ボタン。`key` は実際にキー操作が効く状態のときだけ渡す。
private struct WorktreeCleanActionButton: View {
  let key: String?
  let label: String
  let enabled: Bool
  let action: () -> Void
  @State private var hovering = false

  private var isHovered: Bool { hovering && enabled }

  var body: some View {
    Button(action: action) {
      Group {
        if let key {
          surface {
            HStack(spacing: 0) {
              Text(key)
                .foregroundStyle(Color.theme.accentBright)
                .fixedSize()
              TruncatingSlot(label, leading: 4) { labelText($0) }
            }
          }
        } else {
          // キー表記が無い状態でラベルが読める幅に満たないときは、空枠を残さずボタンごと畳む。
          TruncatingSlot(label) { text in
            surface { labelText(text) }
          }
          .contentShape(Rectangle())
        }
      }
      .font(Font.theme.meta)
    }
    .buttonStyle(WorktreeCleanPressedButtonStyle())
    .focusable(false)
    .disabled(!enabled)
    .onHover { hovering = $0 }
    .onChange(of: enabled) { if !enabled { hovering = false } }
  }

  private func labelText(_ text: String) -> some View {
    Text(text)
      .foregroundStyle(enabled ? Color.theme.textPrimary : Color.theme.textMuted)
  }

  private func surface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    content()
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
      .background(RoundedRectangle(cornerRadius: 5).fill(fill))
      .overlay(
        RoundedRectangle(cornerRadius: 5)
          .strokeBorder(borderColor, lineWidth: Theme.Stroke.hairline)
      )
      .opacity(enabled ? 1 : Theme.Opacity.disabled)
      .contentShape(RoundedRectangle(cornerRadius: 5))
  }

  private var fill: Color {
    guard enabled else { return .clear }
    return isHovered ? Color.theme.accentPrimary.opacity(0.20) : Color.theme.tintAccent
  }

  private var borderColor: Color {
    guard enabled else { return Color.theme.surface1 }
    return Color.theme.accentPrimary.opacity(isHovered ? 0.85 : 0.55)
  }
}

/// 掃除の削除中の中断ボタン。初回実行中・再試行中を問わず常時押下可能（`exitOrCancelClean` は冪等）。
private struct WorktreeCleanCancelButton: View {
  let label: String
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Text(label)
        .font(Font.theme.meta)
        .foregroundStyle(hovering ? Color.theme.textPrimary : Color.theme.textMuted)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(
          RoundedRectangle(cornerRadius: 5).fill(hovering ? Color.theme.plainPillFill : .clear)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 5)
            .strokeBorder(
              hovering ? Color.theme.borderInk.opacity(0.35) : Color.theme.surface2,
              lineWidth: Theme.Stroke.hairline)
        )
        .contentShape(RoundedRectangle(cornerRadius: 5))
    }
    .buttonStyle(WorktreeCleanPressedButtonStyle())
    .focusable(false)
    .onHover { hovering = $0 }
  }
}
