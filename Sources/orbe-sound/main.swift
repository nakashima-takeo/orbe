import Foundation

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty {
  print(usage)
  exit(2)
}
switch args[0] {
case "--help", "-h":
  print(usage)
  exit(0)
case "list":
  runList(Array(args.dropFirst()))
case "render":
  runRender(Array(args.dropFirst()))
case "play":
  runPlay(Array(args.dropFirst()))
case "analyze":
  runAnalyze(Array(args.dropFirst()))
case "board":
  runBoard(Array(args.dropFirst()))
default:
  usageDie("unknown command: \(args[0])")
}
