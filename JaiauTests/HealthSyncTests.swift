import Foundation
import Testing
@testable import Jaiau

/// Сбои «Здоровья» не должны отнимать пройденное.
@MainActor
struct HealthSyncTests {
    let hour = Fixtures.date(2026, 9, 28, 8)
    struct Locked: Error {}

    @Test("«Здоровье» не ответило: километры, шаги и дневник остаются, стоянка не объявляется дважды")
    func failedRead() async {
        var h = await Harness(start: Fixtures.autumn)
        let log = h.recordNotifications()
        await h.health(steps: [hour: 100_000], km: [hour: 130])
        let before = log.ids()
        #expect(before.contains("stop-kengir"))

        h.engine.readHealth = { _ in throw Locked() }
        await h.engine.syncSteps()
        #expect(abs(h.engine.totalKm - 130) < 0.0001)
        #expect(h.engine.stepsToday == 100_000)
        #expect(h.engine.state?.hourlySteps.isEmpty == false)
        #expect(h.engine.lastError != nil)

        await h.health(steps: [hour: 100_000], km: [hour: 130])
        #expect(log.ids() == before)
        #expect(h.engine.lastError == nil)
    }

    @Test("Доступ отозван: пустой ответ не обнуляет путь")
    func emptyAnswer() async {
        let h = await Harness(start: Fixtures.autumn)
        await h.health(steps: [hour: 10_000], km: [hour: 8])
        await h.health(steps: [:], km: [:])
        #expect(abs(h.engine.kmToday - 8) < 0.0001)
        #expect(h.engine.stepsToday == 10_000)
    }

    @Test("Доступ только за последние дни: старые дни остаются, новые обновляются")
    func limitedHistory() async {
        let h = await Harness(start: Fixtures.autumn)
        await h.health(steps: [hour: 10_000], km: [hour: 8])
        h.clock.advance(days: 1)
        let next = hour.addingTimeInterval(86_400)
        await h.health(steps: [hour: 10_000, next: 1_000], km: [hour: 8, next: 0.7])
        await h.health(steps: [next: 5_000], km: [next: 4])
        #expect(h.engine.state?.healthSteps == [DayKey.key(hour): 10_000, DayKey.key(next): 5_000])
        #expect(h.engine.state?.healthDistanceKm == [DayKey.key(hour): 8, DayKey.key(next): 4])
        #expect(h.engine.state?.hourlySteps.count == 2)
    }

    @Test("Километры уточнились в меньшую сторону: принимаем, но о стоянке второй раз не сообщаем")
    func correctedDown() async {
        var h = await Harness(start: Fixtures.autumn)
        let log = h.recordNotifications()
        await h.health(steps: [hour: 100_000], km: [hour: 130])
        await h.health(steps: [hour: 80_000], km: [hour: 60])
        #expect(abs(h.engine.totalKm - 60) < 0.0001)
        await h.health(steps: [hour: 100_000], km: [hour: 130])
        #expect(log.ids().filter { $0 == "stop-kengir" }.count == 1)
    }
}
