public enum SecureChannelFailure: Error {
  case unknownRegistration
  case ownKeyUnusable
  case rejected
  case timedOut
  case tooMuchWaiting
  case volumeLimitReached
}
