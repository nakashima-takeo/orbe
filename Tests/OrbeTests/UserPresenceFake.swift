import Foundation

@testable import Orbe

final class UserPresenceFake {
  var reading = UserPresence.Reading()
  let clock = ManualClock()
  private var onChange: () -> Void = {}

  var presence: UserPresence {
    UserPresence(
      read: { [self] in reading },
      observe: { [self] in
        onChange = $0
        return []
      }, clock: clock.makeTimers().clock)
  }

  func change(_ update: (inout UserPresence.Reading) -> Void) {
    update(&reading)
    onChange()
  }

  func pass(_ seconds: TimeInterval) {
    reading.secondsSinceInput += seconds
    reading.secondsSinceOperation += seconds
    clock.advance(by: seconds)
  }
}
