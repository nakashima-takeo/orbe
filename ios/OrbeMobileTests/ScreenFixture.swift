import SwiftUI
import Testing

@testable import OrbeMobile

@MainActor final class ShownScreen {
  private let host: UIViewController
  private let render: () -> Void

  init(
    _ subject: Subject, in state: AppState, size: CGSize = CGSize(width: 402, height: 874)
  ) async {
    let host = UIHostingController(
      rootView: VStack(spacing: 0) { DetailScreen(subject: subject) }
        .environment(state)
        .frame(width: size.width, height: size.height)
        .ignoresSafeArea())
    self.host = host
    render = { host._render(seconds: 0.02) }
    view.frame = CGRect(origin: .zero, size: size)
    await update()
  }

  func update() async {
    for _ in 0..<3 {
      view.setNeedsLayout()
      view.layoutIfNeeded()
      render()
      await Task.yield()
    }
  }

  var content: UIScrollView? {
    scrollViews.first { !($0 is UITextView) && $0.bounds.width == view.bounds.width }
  }

  var queue: UIScrollView? {
    scrollViews.first { !($0 is UITextView) && $0.bounds.width < view.bounds.width }
  }

  var input: UIScrollView? { scrollViews.first { $0 is UITextView } }

  func frame(of scrollView: UIScrollView) -> CGRect {
    scrollView.convert(scrollView.bounds, to: view)
  }

  func pixels(below top: CGFloat) throws -> [UInt8] {
    let top = top.rounded(.up)
    let area = CGRect(x: 0, y: top, width: view.bounds.width, height: view.bounds.height - top)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.preferredRange = .standard
    let image = UIGraphicsImageRenderer(bounds: area, format: format).image {
      view.layer.render(in: $0.cgContext)
    }
    let pixels = [UInt8](try #require(image.cgImage?.dataProvider?.data) as Data)
    try #require(Set(pixels).count > 10, "文字が描かれていません")
    return pixels
  }

  private var view: UIView { host.view }

  private var scrollViews: [UIScrollView] { scrollViews(in: view) }

  private func scrollViews(in view: UIView) -> [UIScrollView] {
    view.subviews.flatMap { scrollViews(in: $0) } + [view as? UIScrollView].compactMap(\.self)
  }
}
