import AppKit
import OrbeEditorCore

extension WindowController {
  func unsavedDocuments() -> [EditorDocument] {
    workspaces.flatMap(store.groups(in:)).flatMap { faces(of: $0).unsavedDocuments() }
  }

  func confirmDiscard(
    _ unsaved: [EditorDocument],
    currentUnsaved: @escaping () -> [EditorDocument]?,
    then proceed: @escaping () -> Void,
    onCancel: @escaping () -> Void = {}
  ) {
    MainActor.assumeIsolated {
      UnsavedGate.alert(count: unsaved.count, language: localization.language).beginSheetModal(
        for: window
      ) { [weak self] response in
        guard let self, !self.isTerminatingHarness, let current = currentUnsaved() else {
          onCancel()
          return
        }
        let currentIds = Set(current.map(ObjectIdentifier.init))
        let discarding = unsaved.filter { $0.isDirty && currentIds.contains(ObjectIdentifier($0)) }
        if UnsavedGate.proceed(response, discarding: discarding) {
          proceed()
        } else {
          onCancel()
        }
      }
    }
  }
}
