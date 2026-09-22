/// Кэш шейпинга (спек §10, решение 7). Ключ — (props, wrapWidth). Двухуровневый: результат без переносов
/// (wrapWidth = .infinity) верен для любой maxWidth ≥ его ширины; иначе точная ширина. Уборка: записи, не тронутые
/// 240 layout-поколений, — при переполнении highWater и, независимо от него, раз в 240 поколений (только когда
/// записей больше базового highWater). Один триггер по highWater не подметал бы никогда после пикового экрана:
/// highWater поднимался бы до 2×пик и оставался там, а count после ухода с экрана уже меньше. Поэтому highWater
/// пересчитывается после каждой уборки и может убывать до базовых 4096.
struct TextCache: Sendable {
  struct Key: Hashable, Sendable { var props: TextProps; var width: Float }
  struct Entry: Sendable { var shaped: ShapedText; var used: UInt32 }
  var entries: [Key: Entry] = [:]
  var generation: UInt32 = 0
  static let baseHighWater = 4096
  var highWater = TextCache.baseHighWater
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
    // Второй триггер (раз в 240 поколений, ~4 с при 60 Гц) — чтобы кэш сжимался и без переполнения: после
    // экрана на 60k лейблов highWater ≈ 120k, и count 60k никогда бы его не перерос.
    let periodic = generation != 0 && generation % 240 == 0 && entries.count > TextCache.baseHighWater
    guard entries.count > highWater || periodic else { return }
    entries = entries.filter { generation &- $0.value.used < 240 }
    // Живых записей мало → highWater возвращается к базовому, много → удваивается (иначе сцена с 5000 живых
    // лейблов подметала бы каждый layout, ничего не удаляя).
    highWater = max(TextCache.baseHighWater, entries.count * 2)
  }
}
