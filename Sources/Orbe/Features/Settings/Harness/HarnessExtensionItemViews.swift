import SwiftUI

/// `bgSunken` の地と `surface1` の枠のカード（チーム共有ルール詳細面と同じ器）。
struct HarnessExtensionCard<Content: View>: View {
  let title: String?
  @ViewBuilder let content: Content

  init(title: String? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.step) {
      if let title {
        Text(title)
          .font(Font.theme.labelStrong)
          .foregroundStyle(Color.theme.textPrimary)
      }
      content
    }
    .padding(.vertical, Theme.Space.beat)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
  }
}

/// 状態を示す小さなピル。色だけに意味を載せず、必ず文字を伴う。
struct HarnessExtensionPill: View {
  enum Tone {
    case success
    case waiting
    case danger
    case plain
  }

  let text: String
  let tone: Tone

  var body: some View {
    Text(text)
      .font(Font.theme.meta)
      .foregroundStyle(foreground)
      .lineLimit(1)
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(background))
      .fixedSize()
  }

  private var foreground: Color {
    switch tone {
    case .success: Color.theme.success
    case .waiting: Color.theme.stateWaiting
    case .danger: Color.theme.danger
    case .plain: Color.theme.textMuted
    }
  }

  private var background: Color {
    switch tone {
    case .success: Color.theme.tintSuccess
    case .waiting: Color.theme.tintWaiting
    case .danger: Color.theme.tintRed
    case .plain: Color.theme.plainPillFill
    }
  }
}

/// 機械項目（コマンド・URL・パス）の 1 行表示。折り返して全体を読めるようにする。
struct HarnessExtensionCodeText: View {
  let text: HarnessExtensionText

  var body: some View {
    Text(text.text)
      .font(Font.theme.codeSmall)
      .foregroundStyle(Color.theme.textSecondary)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct HarnessExtensionDiagnosticRow: View {
  let item: HarnessExtensionDiagnosticItem
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(alignment: .top, spacing: Theme.Space.step) {
      MarkGlyph(
        kind: item.isError ? .errorCircle : .warning, width: 11,
        color: item.isError ? Color.theme.danger : Color.theme.stateWaiting
      )
      .padding(.top, 2)
      VStack(alignment: .leading, spacing: Theme.Space.hair) {
        Text(item.message.text)
          .font(Font.theme.bodySmall)
          .foregroundStyle(item.isError ? Color.theme.danger : Color.theme.textPrimary)
          .fixedSize(horizontal: false, vertical: true)
        if let location = locationText {
          Text(location)
            .font(Font.theme.codeSmall)
            .foregroundStyle(Color.theme.textMuted)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
        }
      }
    }
  }

  private var locationText: String? {
    let line = item.line.map { l10n.format(.settingsHarnessExtDiagnosticLine, $0) }
    let parts = [item.location?.text, line].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

/// 要素 1 件の見出し行（名前・補足ピル）。実行対象でない要素は名前を弱めて示す。
struct HarnessExtensionItemHeader: View {
  let name: String
  var detail: String?
  var isInvalid = false
  var isConflicted = false
  var badges: [HarnessExtensionBadge] = []
  var isInactive = false
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      Text(name)
        .font(Font.theme.codeSmall)
        .foregroundStyle(isInactive ? Color.theme.textMuted : Color.theme.textPrimary)
        .lineLimit(1)
        .truncationMode(.middle)
        .textSelection(.enabled)
      if let detail {
        Text(detail)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
      }
      ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
        HarnessExtensionPill(text: badge.text, tone: badge.tone)
      }
      if isConflicted {
        HarnessExtensionPill(text: l10n.string(.settingsHarnessExtCollisionBadge), tone: .danger)
      }
      if isInvalid {
        HarnessExtensionPill(text: l10n.string(.settingsHarnessExtInvalidBadge), tone: .danger)
      }
      Spacer(minLength: 0)
    }
  }
}

struct HarnessExtensionMCPRow: View {
  let item: HarnessExtensionMCPItem
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      HarnessExtensionItemHeader(
        name: item.name.text, detail: item.transport, isInvalid: item.isInvalid,
        isConflicted: item.isConflicted, badges: item.badges, isInactive: item.isInactive)
      if let target = item.target {
        HarnessExtensionCodeText(text: target)
      }
      if !item.pairs.isEmpty {
        Text(
          l10n.string(item.pairsAreHeaders ? .settingsHarnessExtHeaders : .settingsHarnessExtEnv)
        )
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        ForEach(Array(item.pairs.items.enumerated()), id: \.offset) { _, pair in
          HarnessExtensionCodeText(
            text: HarnessExtensionText(
              text: pair.key.text + (item.pairsAreHeaders ? ": " : "=") + pair.value.text,
              containsHiddenCharacters: false, truncated: false))
        }
        HarnessExtensionOmittedNote(count: item.pairs.omitted)
      }
      HarnessExtensionDiagnosticList(section: item.diagnostics)
    }
  }
}

struct HarnessExtensionHookRow: View {
  let item: HarnessExtensionHookItem

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      HarnessExtensionItemHeader(
        name: item.event, isInvalid: item.isInvalid, badges: item.badges,
        isInactive: item.isInactive)
      if let target = item.target {
        HarnessExtensionCodeText(text: target)
      }
      HarnessExtensionDiagnosticList(section: item.diagnostics)
    }
  }
}

/// 役割（任意指示）とスキル（本文）。長い本文は既定で折りたたみ、展開と原文コピーを置く。
struct HarnessExtensionDocumentRow: View {
  enum Kind {
    case role
    case skill
  }

  let item: HarnessExtensionDocumentItem
  let kind: Kind
  let onCopyRaw: (String) -> Void
  @Environment(\.localization) private var l10n
  @State private var expanded = false
  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      HarnessExtensionItemHeader(
        name: item.name.text, isInvalid: item.isInvalid, badges: item.badges,
        isInactive: item.isInactive)
      if let description = item.description, !description.text.isEmpty {
        Text(description.text)
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let body = item.body, let raw = item.rawBody, !body.text.isEmpty {
        bodyControls(raw: raw)
        if expanded {
          Text(body.text)
            .font(Font.theme.codeSmall)
            .foregroundStyle(Color.theme.textSecondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Space.step)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.bgSunken))
        }
      }
      HarnessExtensionDiagnosticList(section: item.diagnostics)
    }
  }

  private func bodyControls(raw: String) -> some View {
    HStack(spacing: Theme.Space.beat) {
      Button {
        expanded.toggle()
      } label: {
        Text(l10n.string(toggleKey))
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.accentPrimary)
      }
      .buttonStyle(.plain)
      .fixedSize()
      Button {
        onCopyRaw(raw)
        copied = true
      } label: {
        HStack(spacing: Theme.Space.tick) {
          if copied {
            MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
          }
          Text(
            l10n.string(copied ? .settingsHarnessSharedCopiedRaw : .settingsHarnessSharedCopyRaw))
        }
        .font(Font.theme.codeSmall)
        .foregroundStyle(copied ? Color.theme.success : Color.theme.accentPrimary)
      }
      .buttonStyle(.plain)
      .fixedSize()
      Spacer(minLength: 0)
    }
  }

  private var toggleKey: L10nKey {
    switch (kind, expanded) {
    case (.role, false): .settingsHarnessExtShowInstructions
    case (.role, true): .settingsHarnessExtHideInstructions
    case (.skill, false): .settingsHarnessExtShowBody
    case (.skill, true): .settingsHarnessExtHideBody
    }
  }
}

struct HarnessExtensionDiagnosticList: View {
  let section: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>

  var body: some View {
    if !section.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Space.tick) {
        ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
          HarnessExtensionDiagnosticRow(item: item)
        }
        HarnessExtensionOmittedNote(count: section.omitted)
      }
    }
  }
}

/// 表示しなかった件数の注記。
struct HarnessExtensionOmittedNote: View {
  let count: Int
  @Environment(\.localization) private var l10n

  var body: some View {
    if count > 0 {
      Text(l10n.format(.settingsHarnessExtOmitted, count))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
    }
  }
}

struct HarnessExtensionMetaFieldsView: View {
  let fields: [HarnessExtensionMetaField]
  @Environment(\.localization) private var l10n

  var body: some View {
    if !fields.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Space.tick) {
        ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
          HarnessExtensionLabeledValue(label: l10n.string(field.labelKey), value: field.value.text)
        }
      }
    }
  }
}

/// 「ラベル  値」の 1 行。値は折り返して全体を読めるようにする。
struct HarnessExtensionLabeledValue: View {
  let label: String
  let value: String

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
      Text(label)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .frame(width: 96, alignment: .leading)
      Text(value)
        .font(Font.theme.bodySmall)
        .foregroundStyle(Color.theme.textPrimary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
