enum SampleScreen: String, CaseIterable {
  case list, gw, emit, plan, docs, job, mac, fail, offline
  case spaces, rate, server, new, add, confirm, number, chosen, rekeyed, refused, settings
  case diff, heading, arguments, omitted, tail
  case connecting, none, multi, scope, sending, cut, unreadable
  case answered, blocked, dormant, older, background, notice
  case sources, partial, picked, folder
  case creating, starts, ended, failed, unknown, closed, stalled, failedUnreadable
  case working, queued, queuedMore, queuedOpen, queuedFull, queuedSent, sentAfter
  case queuedWait, queuedMac, queueTyping, queuedStop, queueSending, queueRefused
  case cancelling, cancelFailed, cancelGone, noQueue
}
