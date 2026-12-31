import SwiftUI
import VisionKit

struct CodeScanner: UIViewControllerRepresentable {
  static var isSupported: Bool { DataScannerViewController.isSupported }

  let isScanning: Bool
  let read: (String) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(read: read) }

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
    scanner.delegate = context.coordinator
    return scanner
  }

  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
    context.coordinator.read = read
    if isScanning { try? scanner.startScanning() } else { scanner.stopScanning() }
  }

  static func dismantleUIViewController(
    _ scanner: DataScannerViewController, coordinator: Coordinator
  ) {
    scanner.stopScanning()
  }

  final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    var read: (String) -> Void

    init(read: @escaping (String) -> Void) { self.read = read }

    func dataScanner(
      _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for case .barcode(let code) in addedItems {
        if let text = code.payloadStringValue { read(text) }
      }
    }
  }
}
