import Testing
import Foundation
import Metal
import ImageIO
import CoreGraphics
@testable import Blink

/// side×side PNG одного серого.
private func png(_ side: Int, _ gray: CGFloat) -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
  ctx.setFillColor(CGColor(colorSpace: space, components: [gray, gray, gray, 1])!)
  ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  CGImageDestinationFinalize(dest)
  return data as Data
}

/// Сливает inbox, пока ни одна из картинок не останется в загрузке (≤ 2 с): декод идёт в фоне. Тест играет роль
/// render thread'а — обращения к store последовательны.
private func settle(_ store: ImageStore, _ ids: [ImageID]) async {
  for _ in 0..<400 {
    store.drain()
    if ids.allSatisfy({ store.status($0) != .loading }) { return }
    try? await Task.sleep(for: .milliseconds(5))
  }
}

/// Бюджет — три картинки 16×16 (по 1024 байта): четвёртая выталкивает давно неиспользованную, её слот возвращается
/// через reuseDelay кадров, а сама картинка при следующем появлении декодируется заново.
@Test func storeEvictsLeastRecentlyUsedOverBudgetAndRecyclesSlotsLater() async throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let store = ImageStore(device: ctx.device, textures: table)
  store.budget = 3 * 1024
  let ids = (0..<4).map { ImageRegistry.shared.id(for: .data(png(16, CGFloat($0) * 0.2 + 0.1))) }
  store.beginFrame()                                                       // кадр 1: просим все четыре
  for id in ids { #expect(store.resolve(id, maxPixel: 16) == nil) }
  await settle(store, ids)
  #expect(ids.allSatisfy { store.status($0) == .ready } && store.bytes == 4 * 1024
          && table.freeSlots == TextureTable.capacity - 4)
  store.beginFrame()                                                       // кадр 2: все нужны были на кадре 1 — никого
  #expect(store.bytes == 4 * 1024)
  for id in ids.dropFirst() { _ = store.resolve(id, maxPixel: 16) }        // первая больше не нужна
  store.beginFrame()                                                       // кадр 3: вытесняется первая
  #expect(store.status(ids[0]) == .absent && store.bytes == 3 * 1024)
  // слот отставлен, но ещё не свободен
  #expect(table.freeSlots == TextureTable.capacity - 4 && table.availableSlots == TextureTable.capacity - 3)
  for _ in 0..<3 { store.beginFrame() }                                    // кадры 4…6
  #expect(table.freeSlots == TextureTable.capacity - 4)
  store.beginFrame()                                                       // кадр 7 = 3 + reuseDelay
  #expect(table.freeSlots == TextureTable.capacity - 3)
  #expect(store.resolve(ids[0], maxPixel: 16) == nil && store.status(ids[0]) == .loading)
}

/// Запрос, который 40 кадров никто не подтверждал, не становится текстурой: его выбрасывает очередь (если воркер
/// не успел начать) или drain (если декод уже пришёл).
@Test func staleRequestNeverBecomesATexture() async throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let store = ImageStore(device: ctx.device, textures: table)
  let id = ImageRegistry.shared.id(for: .data(png(8, 0.5)))
  store.beginFrame()
  _ = store.resolve(id, maxPixel: 8)
  for _ in 0..<40 { store.beginFrame() }
  await settle(store, [id])
  #expect(store.status(id) == .absent && table.freeSlots == TextureTable.capacity && store.bytes == 0)
}

/// Пункт 8 фикс-волны: все слоты заняты, но один только отставлен (вернётся через reuseDelay) — декод без
/// свободного слота всё-таки считается изменением, иначе на статичном экране пересборка ни разу не перезапросит
/// картинку и та не дождётся освободившегося слота (drain() больше не увидит этот decode — inbox уже пуст).
@Test func drainCountsNoSlotDropAsChangedWhenSlotIsOnlyRetired() async throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let store = ImageStore(device: ctx.device, textures: table)
  let dummy = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 0, 0, 255])
  var last: UInt32 = 0
  for _ in 0..<TextureTable.capacity { last = table.register(dummy) }   // слотов больше нет
  table.retire(last, frame: 1)                                          // один отставлен — вернётся не раньше reuseDelay
  #expect(table.freeSlots == 0 && table.availableSlots == 1)

  let id = ImageRegistry.shared.id(for: .data(png(8, 0.5)))
  store.beginFrame()
  #expect(store.resolve(id, maxPixel: 8) == nil)
  var sawChanged = false
  for _ in 0..<400 {
    if store.drain() { sawChanged = true; break }
    if store.status(id) != .loading { break }
    try? await Task.sleep(for: .milliseconds(5))
  }
  #expect(sawChanged && store.status(id) == .absent)   // сброшен (слота под текстуру нет), но в счёт — есть на что рассчитывать
}

@Test func retiredSlotComesBackAfterReuseDelay() throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let slot = table.register(PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 0, 0, 255]))
  let free = table.freeSlots
  table.retire(slot, frame: 10)
  #expect(table.freeSlots == free && table.availableSlots == free + 1)
  table.recycle(frame: 13)
  #expect(table.freeSlots == free)
  table.recycle(frame: 14)
  #expect(table.freeSlots == free + 1 && table.availableSlots == free + 1)
}

@Test @UIActor func missingBundleImageBecomesEmptySource() {
  #expect(Image(named: "definitely-missing.png").source == .data(Data()))
}
