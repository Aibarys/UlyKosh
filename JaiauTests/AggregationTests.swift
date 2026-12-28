import Foundation
import Testing
@testable import Jaiau

/// Перевод почасовых итогов «Здоровья» в дневные шаги и километры.
@MainActor
struct AggregationTests {
    let key = DayKey.key(Fixtures.date(2026, 9, 28, 9))
    func hour(_ h: Int) -> Date { Fixtures.date(2026, 9, 28, h) }

    @Test("Шаги и расстояние берутся из «Здоровья» как есть")
    func distanceFromHealth() {
        let totals = GameEngine.aggregate(steps: [hour(10): 1200, hour(11): 800], km: [hour(10): 0.9, hour(11): 0.6], stride: 0.7)
        #expect(totals.steps[key] == 2000)
        #expect(abs((totals.km[key] ?? 0) - 1.5) < 0.0001)
        #expect(totals.hourly[key]?[10] == 1200)
        #expect(totals.hourly[key]?[11] == 800)
    }

    @Test("Короткий шаг: расстояние «Здоровья» не подменяется длиной шага")
    func shortStride() {
        let totals = GameEngine.aggregate(steps: [hour(10): 1000], km: [hour(10): 0.45], stride: 0.7)
        #expect(abs((totals.km[key] ?? 0) - 0.45) < 0.0001)
    }

    @Test("Беговая дорожка: шаги есть, расстояния нет — километры по длине шага")
    func treadmill() {
        let totals = GameEngine.aggregate(steps: [hour(10): 700, hour(19): 3000], km: [hour(10): 0.5], stride: 0.7)
        #expect(totals.steps[key] == 3700)
        #expect(abs((totals.km[key] ?? 0) - (0.5 + 2.1)) < 0.0001)
    }

    @Test("Дорожка и улица в один час: крохи расстояния не отменяют шаги")
    func treadmillWithShortWalk() {
        let totals = GameEngine.aggregate(steps: [hour(19): 3100], km: [hour(19): 0.07], stride: 0.7)
        #expect(abs((totals.km[key] ?? 0) - 2.17) < 0.0001)
    }

    @Test("Расстояние без шагов тоже засчитывается")
    func distanceOnly() {
        let totals = GameEngine.aggregate(steps: [:], km: [hour(10): 1.2], stride: 0.7)
        #expect(totals.steps[key] == 0)
        #expect(abs((totals.km[key] ?? 0) - 1.2) < 0.0001)
    }
}
