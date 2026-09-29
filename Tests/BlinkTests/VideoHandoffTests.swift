import Testing
import Foundation
import AVFoundation
import QuartzCore
@testable import Blink

/// Строка ленты и оверлей pinch-zoom над одним `AVPlayer` (handoff, п. 3 анализа готовности ленты). Слои — по флагам,
/// каждый на своём месте: смена соседа элемент не пересоздаёт.
private struct Handoff: View, Equatable {
  let player: AVPlayer
  var row = true, overlay = false
  nonisolated static func == (a: Self, b: Self) -> Bool { a.player === b.player && a.row == b.row && a.overlay == b.overlay }
  var body: some View {
    HStack {
      if row { VideoLayer(player: player).frame(width: 32, height: 16) }
      if overlay { VideoLayer(player: player).frame(width: 32, height: 16) }
    }
  }
}

/// Сцена 64×16 со своим store; тест играет роль render thread'а (`next`), как VideoHarness.
@MainActor private final class HandoffHarness {
  let player: AVPlayer
  let scene = Scene(viewport: SIMD2(64, 16))
  let store: ImageStore
  var frame = FrameBatches()

  init(player: AVPlayer? = nil) async throws {
    self.player = if let player { player } else { AVPlayer(url: try await video.value) }
    let ctx = try MetalContext.make()
    store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
  }

  func show(row: Bool = true, overlay: Bool = false) async {
    await Task { @UIActor [scene, player] in
      scene.setContent(Handoff(player: player, row: row, overlay: overlay))
      _ = scene.commit()
    }.value
  }

  var ids: [UInt32] {
    scene.source.snapshot.ops.filter { $0.kind == .image && ImagePayload.isVideo($0.paint) }.map { ImagePayload.decode($0.paint).id }
  }

  @discardableResult
  func next() -> Bool {
    scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, images: store, nextFrameTime: CACurrentMediaTime()))
  }

  /// Первый слой на экране с кадром; `playing` — играет, иначе пауза точно на 0.1 с и новых кадров у output'а нет.
  func firstFrame(playing: Bool) async throws -> UInt32 {
    await show()
    let id = try #require(ids.first)
    #expect(await until { VideoRegistry.shared.output(id) != nil && player.currentItem?.status == .readyToPlay })
    if playing {
      player.play()
    } else {
      await player.seek(to: CMTime(seconds: 0.1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    #expect(await until { next(); return frame.quads.count == 1 })
    if !playing { for _ in 0..<5 { next(); try await Task.sleep(for: .milliseconds(10)) } }   // дотянуть кадр seek'а
    return id
  }
}

/// Решение 5 плана 21: все `VideoLayer` одного `AVPlayer` — одна запись VideoRegistry, один output на item'е и один
/// последний кадр. Расширение `VideoTests`: реестр процесс-глобальный, тесты видео идут последовательно.
extension VideoTests {
  @Test func twoLayersOfOnePlayerShareOneEntryAndOneOutput() async throws {
    let h = try await HandoffHarness()
    await h.show(overlay: true)
    let ids = h.ids
    #expect(ids.count == 2 && ids[0] == ids[1])
    #expect(await until { VideoRegistry.shared.output(ids[0]) != nil && h.player.currentItem?.status == .readyToPlay })
    #expect(h.player.currentItem?.outputs.count == 1 && VideoRegistry.shared.output(ids[0]) === h.player.currentItem?.outputs.first)
  }

  /// Второй слой, появившийся после первого кадра, рисует тот же кадр в первом же построенном кадре — и на паузе, где
  /// новых кадров у output'а нет: в той же сцене (тот же слот) и в другой сцене со своим store (последний кадр записи).
  @Test(arguments: [false, true])
  func secondLayerDrawsTheSameFrameAtOnce(playing: Bool) async throws {
    let h = try await HandoffHarness()
    let id = try await h.firstFrame(playing: playing)
    await h.show(overlay: true)
    #expect(h.ids == [id, id])
    #expect(h.next() && h.frame.quads.count == 2 && h.frame.quads[0].slot == h.frame.quads[1].slot)
    var list = DisplayList()
    DisplayListBuilder.build(h.scene.source.snapshot, images: h.store, time: 0, into: &list)
    #expect(list.quads.count == 2 && list.videos == [id])            // опрос output'а — один на плеер

    let other = try await HandoffHarness(player: h.player)           // оверлей в своей сцене со своим store
    await other.show()
    #expect(other.ids == [id])
    #expect(other.next() && other.frame.quads.count == 1)
    #expect(h.player.currentItem?.outputs.count == 1)
  }

  /// Снятие первого слоя: второй продолжает с тем же кадром, запись и output живы. Снятие обоих — запись и output сняты.
  @Test func removingOneLayerKeepsTheOtherAndItsOutput() async throws {
    let h = try await HandoffHarness()
    let id = try await h.firstFrame(playing: false)
    await h.show(overlay: true)
    #expect(h.next() && h.frame.quads.count == 2)
    let item = try #require(h.player.currentItem)
    await h.show(row: false, overlay: true)
    #expect(h.ids == [id] && VideoRegistry.shared.contains(id))
    #expect(h.next() && h.frame.quads.count == 1)
    try await Task.sleep(for: .milliseconds(50))                     // detach снятой записи успел бы дойти до main
    #expect(item.outputs.count == 1 && VideoRegistry.shared.output(id) === item.outputs.first)
    h.next()
    #expect(h.frame.quads.count == 1)
    await h.show(row: false, overlay: false)
    #expect(!VideoRegistry.shared.contains(id))
    #expect(await until { item.outputs.isEmpty })
    #expect(h.next() && h.frame.quads.isEmpty)
  }

  /// Output один на плеер и новый кадр выдаёт одному store — тому, что спросил первым. Другая сцена над тем же плеером
  /// берёт его последним кадром записи на своём опросе и не замирает.
  @Test func frameTakenByOneStoreReachesTheOther() async throws {
    let h = try await HandoffHarness()
    _ = try await h.firstFrame(playing: false)
    let other = try await HandoffHarness(player: h.player)
    await other.show()
    #expect(other.next() && other.frame.quads.count == 1)
    await h.player.seek(to: CMTime(seconds: 0.4, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    #expect(await until { h.next() })                                // новый кадр забрал store h
    #expect(other.next() && other.frame.quads.count == 1)            // и он дошёл до other
  }
}
