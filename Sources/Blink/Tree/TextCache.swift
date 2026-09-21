/// Кэш шейпинга (спек §10, решение 7). Ключ — (props, wrapWidth). Двухуровневый: результат без переносов
/// (wrapWidth = .infinity) верен для любой maxWidth ≥ его ширины; иначе точная ширина. Уборка: записи, не тронутые
/// 240 layout-поколений, когда записей больше highWater; highWater удваивается, если убирать почти нечего
/// (иначе сцена с 5000 живых лейблов чистилась бы каждый layout).
struct TextCache: Sendable {
  struct Key: Hashable, Sendable { var props: TextProps; var width: Float }
  struct Entry: Sendable { var shaped: ShapedText; var used: UInt32 }
  var entries: [Key: Entry] = [:]
  var generation: UInt32 = 0
  var highWater = 4096
  /// Сколько обращений дошло до шейпинга (тесты, бенчмарк).
  var misses = 0

  mutating func shaped(_ p: TextProps, maxWidth: Float) -> ShapedText {
    let free = Key(props: p, width: .infinity)
    if let s = touch(free), s.size.x <= maxWidth { return s }
    if maxWidth.isFinite, let s = touch(Key(props: p, width: maxWidth)) { return s }
    misses += 1
    // Сначала без переносов: влезает — это и есть ответ (и он же обслужит все ширины ≥ его).
    let s = entries[free]?.shaped ?? insert(free, TextShaper.shape(p, maxWidth: .infinity))
    if s.size.x <= maxWidth { return s }
    return insert(Key(props: p, width: maxWidth), TextShaper.shape(p, maxWidth: maxWidth))
  }

  private mutating func touch(_ k: Key) -> ShapedText? {
    guard let i = entries.index(forKey: k) else { return nil }
    entries.values[i].used = generation
    return entries.values[i].shaped
  }

  private mutating func insert(_ k: Key, _ s: ShapedText) -> ShapedText {
    entries[k] = Entry(shaped: s, used: generation)
    return s
  }

  /// Раз на layout(root:). Уборка редкая: filter строит новый словарь.
  mutating func nextGeneration() {
    generation &+= 1
    guard entries.count > highWater else { return }
    let before = entries.count
    entries = entries.filter { generation &- $0.value.used < 240 }
    if entries.count > before / 2 { highWater = entries.count * 2 }
  }
}
