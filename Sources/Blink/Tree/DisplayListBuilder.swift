public enum DisplayListBuilder {
  /// Render thread. Чистая: `list` определяется snapshot. Rect-op → тень (если есть), затем заливка/бордер.
  /// opacity умножает альфу каждого примитива (спек §6, v1: перекрывающиеся дети складываются неточно).
  public static func build(_ s: FrameSnapshot, into list: inout DisplayList) {
    list.reset()
    // Индексный цикл, а не for-in: в Debug for-in по ContiguousArray идёт через witness-корутину
    // `Collection.subscript`, и её кадр — malloc на элемент. Конкретный `s.ops[i]` — обычный getter.
    var i = 0
    while i < s.ops.count {
      let op = s.ops[i]
      i += 1
      switch op.kind {
      case .pushClip: list.pushClip(op.frame)
      case .popClip: list.popClip()
      case .rect:
        let p = s.paint[Int(op.paint)]
        let a = SIMD4<Float>(1, 1, 1, op.opacity)
        if p.hasShadow {
          list.addRect(RectInstance(origin: op.frame.origin + p.shadowOffset, size: op.frame.size, radii: p.radii,
                                    color0: p.shadowColor.simd * a, blur: p.shadowBlur))
        }
        if p.hasFill {
          list.addRect(RectInstance(origin: op.frame.origin, size: op.frame.size, radii: p.radii,
                                    color0: p.fill.simd * a, color1: p.gradientAxis == 0 ? nil : p.fill2.simd * a,
                                    borderColor: p.borderColor.simd * a, borderWidth: p.borderWidth,
                                    gradientAxis: Float(p.gradientAxis)))
        }
      }
    }
  }
}
