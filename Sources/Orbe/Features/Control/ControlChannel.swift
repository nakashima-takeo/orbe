import Foundation

protocol ByteChannel: AnyObject {
  func open(for owner: any ControlChannelOwner)
  func send(_ bytes: Data)
  func close()
}

protocol ControlChannel: ByteChannel {
  var isDelivered: Bool { get }

  func closeAfterDelivery()
}

protocol ControlChannelOwner: AnyObject {
  var queue: DispatchQueue { get }

  func channelDidReceive(_ bytes: Data, validUntil: ContinuousClock.Instant?)
  func channelDidDeliver()
  func channelDidClose()
}
