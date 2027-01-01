import Foundation

protocol ControlChannel: AnyObject {
  var isDelivered: Bool { get }

  func open(for owner: any ControlChannelOwner)
  func send(_ bytes: Data)
  func close()
  func closeAfterDelivery()
}

protocol ControlChannelOwner: AnyObject {
  var queue: DispatchQueue { get }

  func channelDidReceive(_ bytes: Data, validUntil: ContinuousClock.Instant?)
  func channelDidDeliver()
  func channelDidClose()
}
