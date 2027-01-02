public protocol SecretHolding: CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{}

extension SecretHolding {
  public var description: String { "\(Self.self)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: []) }
}
