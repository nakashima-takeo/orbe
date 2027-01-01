import Foundation

protocol ControlChannel: AnyObject {
  var isDelivered: Bool { get }

  func open(for owner: any ControlChannelOwner)
  func send(_ bytes: Data)
  func close()
}

protocol ControlChannelOwner: AnyObject {
  func channelDidReceive(_ bytes: Data)
  func channelDidDeliver()
  func channelDidClose()
}
