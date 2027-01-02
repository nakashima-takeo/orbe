import OrbeRemoteWire

// この iPhone から最後に送った指示。Mac から読んだ会話には混ぜず、会話を出すたびに適用する。
struct SentInstruction {
  let text: String
  let stateChangedAt: RemoteTimestamp?
  let before: Conversation?
  // 指示は受け付けられたが、状態が変わった後の会話はまだ読んでいない。
  var isAwaitingStart = false

  func applied(to reading: Reading<Conversation>) -> Reading<Conversation> {
    let read = reading.conversation ?? Conversation()
    let isMissing = read.hasSameExchange(as: before ?? Conversation())
    let isRecorded = read.hasSameExchange(as: (before ?? read).followed(by: text))
    let isInProgress =
      reading.row.stateChangedAt == stateChangedAt
      ? isAwaitingStart && (isMissing || isRecorded) : read.isInProgress && isRecorded
    guard isInProgress else { return reading }
    return Reading(value: .loaded(read.followed(by: text)), row: reading.row)
  }
}
