import AppKit
import GhosttyKit

final class GhosttySurfaceScrollView: NSView {
  private let scrollView = NSScrollView()
  private let documentView = NSView(frame: .zero)
  let surfaceView: GhosttySurfaceView
  private var observers: [NSObjectProtocol] = []
  private var isLiveScrolling = false
  private var lastSentRow: Int?
  private var scrollbar: ghostty_action_scrollbar_s?

  init(surfaceView: GhosttySurfaceView) {
    self.surfaceView = surfaceView
    super.init(frame: .zero)

    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = false
    scrollView.usesPredominantAxisScrolling = true
    scrollView.scrollerStyle = .overlay
    scrollView.drawsBackground = false
    scrollView.contentView.clipsToBounds = false
    scrollView.contentView.postsBoundsChangedNotifications = true
    scrollView.documentView = documentView
    documentView.addSubview(surfaceView)
    addSubview(scrollView)
    surfaceView.scrollWrapper = self
    refreshAppearance()

    observe(NSView.boundsDidChangeNotification, of: scrollView.contentView) {
      $0.synchronizeSurfaceView()
    }
    observe(NSScrollView.willStartLiveScrollNotification, of: scrollView) {
      $0.isLiveScrolling = true
    }
    observe(NSScrollView.didEndLiveScrollNotification, of: scrollView) {
      $0.isLiveScrolling = false
    }
    observe(NSScrollView.didLiveScrollNotification, of: scrollView) { $0.handleLiveScroll() }
    observe(NSScroller.preferredScrollerStyleDidChangeNotification, of: nil) { wrapper in
      wrapper.refreshAppearance()
      wrapper.synchronizeCoreSurface()
    }
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  isolated deinit {
    observers.forEach { NotificationCenter.default.removeObserver($0) }
  }

  override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }

  override func layout() {
    super.layout()
    scrollView.frame = bounds
    surfaceView.frame.size = scrollView.bounds.size
    documentView.frame.size.width = scrollView.bounds.width
    synchronizeScrollView()
    synchronizeSurfaceView()
    synchronizeCoreSurface()
  }

  func updateSurfaceSize() {
    synchronizeCoreSurface()
    needsLayout = true
  }

  func updateScrollbar(_ scrollbar: ghostty_action_scrollbar_s) {
    self.scrollbar = scrollbar
    synchronizeScrollView()
  }

  func refreshAppearance() {
    scrollView.appearance = NSAppearance(named: surfaceView.scrollbarAppearanceName())
    scrollView.scrollerStyle = .overlay
  }

  static func reportedSurfaceSize(scrollContentSize: CGSize, surfaceFrameSize: CGSize) -> CGSize? {
    let width = scrollContentSize.width
    let height = surfaceFrameSize.height
    guard width > 0, height > 0 else { return nil }

    return CGSize(width: width, height: height)
  }

  private func observe(
    _ name: Notification.Name, of object: AnyObject?,
    perform: @escaping @MainActor @Sendable (GhosttySurfaceScrollView) -> Void
  ) {
    let observer = NotificationCenter.default.addObserver(
      forName: name, object: object, queue: .main
    ) {
      [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }

        perform(self)
      }
    }
    observers.append(observer)
  }

  private func synchronizeSurfaceView() {
    surfaceView.frame.origin = scrollView.contentView.documentVisibleRect.origin
  }

  private func synchronizeCoreSurface() {
    let contentSize = Self.reportedSurfaceSize(
      scrollContentSize: scrollView.contentSize, surfaceFrameSize: surfaceView.frame.size)
    guard let contentSize else { return }

    surfaceView.updateSurfaceSize(contentSize: contentSize)
  }

  private func synchronizeScrollView() {
    documentView.frame.size.height = documentHeight()

    let cellHeight = surfaceView.cellSize.height
    if !isLiveScrolling, cellHeight > 0, let scrollbar {
      let offsetY = CGFloat(scrollbar.total - scrollbar.offset - scrollbar.len) * cellHeight
      scrollView.contentView.scroll(to: CGPoint(x: 0, y: offsetY))
      lastSentRow = Int(scrollbar.offset)
    }

    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  private func handleLiveScroll() {
    let cellHeight = surfaceView.cellSize.height
    guard cellHeight > 0 else { return }

    let visibleRect = scrollView.contentView.documentVisibleRect
    let scrollOffset = documentView.frame.height - visibleRect.origin.y - visibleRect.height
    let row = Int(scrollOffset / cellHeight)
    guard row != lastSentRow else { return }

    lastSentRow = row
    surfaceView.performBindingAction("scroll_to_row:\(row)")
  }

  private func documentHeight() -> CGFloat {
    let contentHeight = scrollView.contentSize.height
    let cellHeight = surfaceView.cellSize.height
    guard cellHeight > 0, let scrollbar else { return contentHeight }

    let gridHeight = CGFloat(scrollbar.total) * cellHeight
    let padding = contentHeight - CGFloat(scrollbar.len) * cellHeight
    return gridHeight + padding
  }
}
