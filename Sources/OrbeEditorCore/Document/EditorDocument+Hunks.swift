extension EditorDocument {
  /// ハンクの知らせの種類（→ `onHunksChange`）——値が変わったか、値は変わらずに追いついたか。
  public enum HunksChange: Sendable {
    case changed
    case caughtUp
  }
}
