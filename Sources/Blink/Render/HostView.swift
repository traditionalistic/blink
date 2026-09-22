#if canImport(UIKit)
import UIKit
import QuartzCore

open class BlinkHostView: UIView {
  open override class var layerClass: AnyClass { CAMetalLayer.self }
  public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
  /// weak: владеет циклом вызывающий attach. Нужен, чтобы отдавать ему contentsScale с main thread —
  /// render thread не имеет права читать это свойство слоя сам.
  private weak var loop: FrameLoop?

  public override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = true
    metalLayer.device = MTLCreateSystemDefaultDevice()
    metalLayer.pixelFormat = Renderer.colorFormat
    metalLayer.framebufferOnly = true
    metalLayer.maximumDrawableCount = 3
    metalLayer.presentsWithTransaction = false
  }

  public required init?(coder: NSCoder) { fatalError("BlinkHostView: только программно") }

  open override func didMoveToWindow() {
    super.didMoveToWindow()
    if let scale = window?.screen.nativeScale { metalLayer.contentsScale = scale }
    loop?.setContentsScale(metalLayer.contentsScale)
    setNeedsLayout()
  }

  open override func layoutSubviews() {
    super.layoutSubviews()
    let s = metalLayer.contentsScale
    metalLayer.drawableSize = CGSize(width: bounds.width * s, height: bounds.height * s)
    loop?.setContentsScale(s)
  }

  /// Создаёт Renderer и FrameLoop, запускает цикл. Вызывающий держит FrameLoop.
  public func attach(_ source: FrameSource) throws -> FrameLoop {
    guard let device = metalLayer.device else { throw MetalError.noDevice }
    let renderer = try Renderer(context: MetalContext(device: device))
    let loop = FrameLoop(layer: metalLayer, renderer: renderer, source: source)
    self.loop = loop
    loop.start()
    return loop
  }
}
#endif
