// Mac とデバイスは、この文字列の完全一致で宛先を比べる。書き方を変えると、正しい Mac を拒む。
public enum RemoteEndpoint {
  public static func text(host: String, port: UInt16) -> String { "[\(host)]:\(port)" }
}
