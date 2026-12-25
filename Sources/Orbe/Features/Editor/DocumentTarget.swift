enum DocumentTarget {
  case pointed(UntrustedLink.LineTarget)
  case suggested(UntrustedLink.LineTarget)
  case heading(String)
}
