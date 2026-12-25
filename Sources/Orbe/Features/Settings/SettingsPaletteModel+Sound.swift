import OrbeSound
import SwiftUI

extension SettingsPaletteModel {
  private func applyPreviewEvent(_ event: AgentSoundEvent) {
    previewEvent = event
    rebuild()
    previewSelectedRow()
  }

  func togglePreviewEvent() -> Bool {
    guard isNotificationSoundMode else { return false }
    applyPreviewEvent(previewEvent == .done ? .waiting : .done)
    return true
  }

  func selectPreviewEvent(_ index: Int) {
    guard isNotificationSoundMode, AgentSoundEvent.allCases.indices.contains(index) else { return }
    applyPreviewEvent(AgentSoundEvent.allCases[index])
  }

  func previewSelectedRow() {
    guard isNotificationSoundMode else { return }
    playPreview(
      previewSource(row: render.selected), event: previewEvent,
      target: .notificationSound(row: render.selected))
  }

  private func previewSource(row: Int) -> ResolvedSource? {
    if row == notificationSoundCustomRow {
      guard values.hasUsableCustomSound else { return nil }
      return values.effSoundSource(choice: .custom, event: previewEvent)
    }
    let sounds = NotificationSound.allCases
    let index = row - 1
    return sounds.indices.contains(index) ? .synth(sounds[index]) : nil
  }

  func previewVolumeChange(_ d: SettingDescriptor) {
    guard d.id == .notificationSoundVolume else { return }
    playPreview(
      values.effSoundSource(choice: values.effNotificationSound, event: .done), event: .done,
      target: .rootSetting(d.id))
  }

  func playPreview(_ source: ResolvedSource?, event: AgentSoundEvent, target: PreviewTarget) {
    onPreviewSound?(source, event, values.effNotificationSoundVolume)
    lightPreviewIndicator(source: source, event: event, target: target)
  }

  private func lightPreviewIndicator(
    source: ResolvedSource?, event: AgentSoundEvent, target: PreviewTarget
  ) {
    previewGeneration &+= 1
    let generation = previewGeneration
    guard let source else {
      previewIndicator = nil
      syncPreviewAccessory()
      return
    }
    previewIndicator = PreviewIndicator(target: target, event: event)
    syncPreviewAccessory()
    schedulePreviewEnd(previewDuration(source, event: event)) { [weak self] in
      guard let self, self.previewGeneration == generation else { return }
      self.previewIndicator = nil
      self.syncPreviewAccessory()
    }
  }

  private func previewDuration(_ source: ResolvedSource, event: AgentSoundEvent) -> Double {
    switch source {
    case .synth(let sound): return SoundCatalog.duration(sound, event)
    case .imported(let file):
      return values.customSound(file: file)?.duration ?? SoundImport.maxDuration
    }
  }

  func cancelPreviewIndicator() {
    previewGeneration &+= 1
    previewIndicator = nil
    syncPreviewAccessory()
  }

  func syncPreviewAccessory() {
    guard let indicator = previewIndicator, let row = previewRow(for: indicator.target) else {
      render.rowAccessory = nil
      return
    }
    render.rowAccessory = PaletteModel.RowAccessory(
      row: row, view: AnyView(EqBarsView(color: indicator.event.glyphKind.stateColor)))
  }

  private func previewRow(for target: PreviewTarget) -> Int? {
    switch target {
    case .rootSetting(let id):
      guard case .root = mode else { return nil }
      return visibleRootRows.firstIndex {
        if case .setting(let d) = $0 { return d.id == id }
        return false
      }
    case .notificationSound(let row):
      guard isNotificationSoundMode, render.rows.indices.contains(row) else { return nil }
      return row
    case .soundCustom(let row):
      guard case .notificationSoundCustom = mode else { return nil }
      let index = soundCustomRowIndex(row)
      return render.rows.indices.contains(index) ? index : nil
    }
  }

  func activateNotificationSoundRow() {
    let sounds = NotificationSound.allCases
    if render.selected == 0 {
      assign(SettingChange(SettingKeys.notificationSoundEnabled, false))
    } else if render.selected == notificationSoundCustomRow {
      guard values.hasUsableCustomSound else {
        drillIntoNotificationSoundCustom()
        return
      }
      confirmNotificationSound(.custom)
    } else {
      let index = render.selected - 1
      guard sounds.indices.contains(index) else { return }
      confirmNotificationSound(.preset(sounds[index]))
    }
    returnToRoot()
  }

  private func confirmNotificationSound(_ choice: AgentSoundChoice) {
    let wasEnabled = values.effNotificationSoundEnabled
    assign(SettingChange(SettingKeys.notificationSound, choice))
    if !wasEnabled { assign(SettingChange(SettingKeys.notificationSoundEnabled, true)) }
  }
}
