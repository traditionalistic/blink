/// Выделение или каретка внутри строки поля. Диапазон относится к тому же тексту, что и binding поля.
public struct TextSelection: Hashable, Sendable {
  public enum Indices: Hashable, Sendable {
    case selection(Range<String.Index>)
  }

  public var indices: Indices { didSet { source = nil } }
  private var source: (text: String, offsets: Range<Int>)?

  public init(range: Range<String.Index>) { indices = .selection(range) }
  public init(insertionPoint: String.Index) { self.init(range: insertionPoint..<insertionPoint) }
  public var isInsertion: Bool { range.isEmpty }

  private var range: Range<String.Index> {
    switch indices { case .selection(let range): range }
  }

  public static func == (a: Self, b: Self) -> Bool { a.indices == b.indices }
  public func hash(into hasher: inout Hasher) { hasher.combine(indices) }

  init?(_ offsets: Range<Int>, in text: String) {
    guard let range = Self.range(offsets, in: text) else { return nil }
    self.init(range: range)
    source = (text, offsets)
  }

  func offsets(in text: String) -> Range<Int>? {
    if let source { return source.text.utf8.elementsEqual(text.utf8) ? source.offsets : nil }
    guard range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex,
          let a = range.lowerBound.samePosition(in: text.utf16),
          let b = range.upperBound.samePosition(in: text.utf16) else { return nil }
    let start = text.utf16.distance(from: text.utf16.startIndex, to: a)
    let end = text.utf16.distance(from: text.utf16.startIndex, to: b)
    let offsets = start..<end
    return Self.range(offsets, in: text) == range ? offsets : nil
  }

  private static func range(_ offsets: Range<Int>, in text: String) -> Range<String.Index>? {
    guard offsets.lowerBound >= 0, offsets.upperBound <= text.utf16.count else { return nil }
    let utf16 = text.utf16
    let start = utf16.index(utf16.startIndex, offsetBy: offsets.lowerBound)
    let end = utf16.index(start, offsetBy: offsets.count)
    guard let a = String.Index(start, within: text), let b = String.Index(end, within: text) else { return nil }
    return a..<b
  }
}
