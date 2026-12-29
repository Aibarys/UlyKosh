import Foundation
import Testing
@testable import Jaiau

/// Встречи дня: каталог, условия, хранение и уведомления.
@MainActor
struct EncounterTests {
    private func ids(_ h: Harness, _ date: Date) -> [String] { h.engine.state?.encounters[DayKey.key(date)] ?? [] }

    @Test("В любой месяц и в любой местности есть кого встретить")
    func catalogCoversEverything() {
        #expect(Encounters.byId.count == Encounters.all.count)
        let terrains: [Terrain] = [.river, .ruins, .mountains, .desert, .ford, .mausoleum, .pasture, .steppe, .town]
        for month in 1...12 {
            for terrain in terrains {
                for kind in Encounter.Kind.allCases {
                    let fits = Encounters.all.filter {
                        $0.kind == kind && $0.dates.isEmpty && $0.fits(month: month, terrain: terrain, at: GeoPoint(lat: 48, lon: 60))
                    }
                    #expect(fits.count >= 5, "\(kind) \(terrain) месяц \(month): \(fits.count)")
                }
            }
        }
        for e in Encounters.all {
            #expect(e.months.isSubset(of: Set(1...12)) && !e.months.isEmpty)
            #expect(e.dates.allSatisfy { e.months.contains($0 / 100) }, "\(e.id): праздник вне своих месяцев")
        }
    }

    @Test("Зимой не встречаются черепахи, ежи, сурки и тюльпаны")
    func winterIsWinter() {
        let summerOnly: Set<Pictogram> = [.tortoise, .hedgehog, .marmot, .tulip]
        #expect(!Encounters.nature.contains { summerOnly.contains($0.icon) && !$0.months.isDisjoint(with: [12, 1, 2]) })
    }

    @Test("Природа открывается на первом километре дня, дорога на третьем")
    func thresholds() async {
        let h = await Harness(start: Fixtures.autumn)
        #expect(h.engine.encountersToday.isEmpty && h.engine.kmToNextEncounter == 1)
        h.walk(km: 0.8)
        #expect(h.engine.encountersToday.isEmpty)
        #expect(abs((h.engine.kmToNextEncounter ?? 0) - 0.2) < 0.01)
        h.walk(km: 0.3)
        #expect(h.engine.encountersToday.map(\.kind) == [.nature])
        #expect(abs((h.engine.kmToNextEncounter ?? 0) - 1.9) < 0.01)
        h.walk(km: 2)
        #expect(h.engine.encountersToday.map(\.kind) == [.nature, .road])
        #expect(h.engine.kmToNextEncounter == nil)
        let met = h.engine.encountersToday
        h.walk(km: 5)
        #expect(h.engine.encountersToday == met)
    }

    @Test("Без прогулки встречи нет, полкилометра путника не считаются")
    func idleDay() async {
        let h = await Harness(start: Fixtures.autumn)
        h.clock.advance(days: 5)
        await h.engine.syncSteps()
        #expect(h.engine.state?.encounters.isEmpty == true)
    }

    @Test("Месяц прогулок: каждый день две встречи по сезону и без повторов")
    func monthWithoutRepeats() async {
        let h = await Harness(start: Fixtures.date(2026, 12, 20, 10))
        for _ in 0..<12 {
            h.walk(km: 4)
            #expect(h.engine.encountersToday.count == 2)
            let month = Calendar.current.component(.month, from: h.clock.now)
            #expect(h.engine.encountersToday.allSatisfy { $0.months.contains(month) })
            h.clock.advance(days: 1)
        }
        let all = (h.engine.state?.encounters ?? [:]).values.flatMap { $0 }
        let repeated = Dictionary(grouping: all, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        #expect(repeated.isEmpty, "повторы: \(repeated), местность \(h.engine.sceneTerrain)")
        #expect(h.engine.journalDays.filter { $0.encounters.count == 2 }.count == 12)
    }

    @Test("Когда новое кончилось, возвращается самое давнее")
    func oldestFirst() throws {
        let day = Fixtures.date(2026, 7, 10)
        var seen: [String: String] = [:]
        for (i, e) in Encounters.nature.enumerated() { seen[e.id] = DayKey.key(Fixtures.date(2026, 6, 1 + i % 28)) }
        seen["n-camels"] = "2026-05-01"
        #expect(Encounters.pick(.nature, on: day, terrain: .desert, at: GeoPoint(lat: 44, lon: 65), lastSeen: seen)?.id == "n-camels")
    }

    @Test("Наурыз и Новый год встречаются в свой день, раз за праздник и снова через год")
    func holidays() {
        func road(_ date: Date, _ seen: [String: String] = [:]) -> String? {
            Encounters.pick(.road, on: date, terrain: .steppe, at: GeoPoint(lat: 51, lon: 71), lastSeen: seen)?.id
        }
        #expect(road(Fixtures.date(2026, 3, 21)) == "r-nauryz")
        #expect(road(Fixtures.date(2026, 3, 22), ["r-nauryz": "2026-03-21"]) != "r-nauryz")
        #expect(road(Fixtures.date(2027, 3, 21), ["r-nauryz": "2026-03-21"]) == "r-nauryz")
        #expect(road(Fixtures.date(2026, 12, 31)) == "r-new-year")
        #expect(road(Fixtures.date(2027, 1, 1), ["r-new-year": "2026-12-31"]) != "r-new-year")
        #expect(road(Fixtures.date(2026, 9, 1)) == "r-first-graders")
        for day in 2...20 { #expect(road(Fixtures.date(2026, 3, day)) != "r-nauryz") }
    }

    @Test("Опоздавшие шаги дописывают встречи прошлых дней молча")
    func lateSync() async {
        var h = await Harness(start: Fixtures.autumn)
        h.clock.advance(days: 2)
        let log = h.recordNotifications()
        let first = Fixtures.date(2026, 9, 28, 12), second = Fixtures.date(2026, 9, 29, 12)
        await h.health(steps: [first: 6_000, second: 2_000], km: [first: 4.2, second: 1.4])
        #expect(ids(h, first).count == 2)
        #expect(ids(h, second).count == 1)
        #expect(!log.ids().contains { $0.hasPrefix("encounter") })
    }

    @Test("О встрече на дороге приходит одно уведомление, о звере не приходит")
    func oneNotification() async {
        var h = await Harness(start: Fixtures.autumn)
        let log = h.recordNotifications()
        h.walk(km: 1.5)
        #expect(!log.ids().contains { $0.hasPrefix("encounter") })
        h.walk(km: 2)
        h.walk(km: 2)
        await h.engine.syncSteps()
        #expect(log.ids().filter { $0.hasPrefix("encounter") } == ["encounter-2026-09-28"])
        #expect(log.items.last { $0.id.hasPrefix("encounter") }?.body == h.engine.encountersToday.last?.text)
    }

    @Test("Обновление посреди долгого пути дописывает только последнюю неделю")
    func backfill() async {
        let h = await Harness(start: Fixtures.autumn)
        h.clock.advance(days: 20)
        var steps: [Date: Double] = [:], km: [Date: Double] = [:]
        for i in 0..<20 {
            let hour = Fixtures.date(2026, 9, 28, 12).addingTimeInterval(Double(i) * 86_400)
            steps[hour] = 6_000; km[hour] = 4.2
        }
        await h.health(steps: steps, km: km)
        #expect(h.engine.state?.encounters.count == 6) // Сегодня ещё не ходили.
        #expect(h.engine.state?.encounters.values.allSatisfy { $0.count == 2 } == true)
    }

    @Test("Встреча не пропадает, если километры уточнились в меньшую сторону")
    func keepsAfterCorrection() async {
        let h = await Harness(start: Fixtures.autumn)
        let hour = Fixtures.date(2026, 9, 28, 9)
        await h.health(steps: [hour: 5_000], km: [hour: 3.5])
        let met = h.engine.encountersToday
        #expect(met.count == 2)
        await h.health(steps: [hour: 3_000], km: [hour: 2.1])
        #expect(h.engine.encountersToday == met)
    }

    @Test("Новый путь в тот же день сохраняет встречи и не добавляет лишних")
    func newJourney() async {
        let h = await Harness(start: Fixtures.autumn)
        h.walk(km: 4)
        let met = h.engine.encountersToday
        await h.engine.startJourney(heroName: "", routeId: Routes.all[0].id)
        h.walk(km: 4)
        #expect(met.count == 2 && h.engine.encountersToday == met)
    }

    @Test("Встречи переживают перезапуск, неизвестные id не мешают")
    func survivesRestart() async throws {
        let dir = Fixtures.tempDirectory()
        let clock = TestClock(Fixtures.autumn)
        let engine = GameEngine(storeDirectory: dir, clock: { clock.now })
        await engine.load()
        await engine.startJourney(heroName: "Путник")
        engine.addDebugSteps(6_000)
        let met = engine.encountersToday
        #expect(met.count == 2)
        let again = GameEngine(storeDirectory: dir, clock: { clock.now })
        await again.load()
        #expect(again.encountersToday == met)

        // Старое сохранение без поля и сохранение из более новой версии.
        let data = try JSONEncoder().encode(try #require(engine.state))
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["encounters"] = nil
        let old = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.encounters.isEmpty && old.damagedFields.isEmpty)
        json["encounters"] = ["2026-09-28": ["n-dragon", met[0].id]]
        let newer = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(Journal.encounters(on: "2026-09-28", in: newer) == [met[0]])
    }
}

/// Люди на стоянках своего маршрута.
@MainActor
struct RoadPeopleTests {
    private func route(_ a: String, _ b: String) throws -> (CustomRoute, Route) {
        func place(_ ru: String) -> Place { PlaceStore.shared.places.first { $0.ru == ru && $0.rank <= 3 }! }
        let custom = try #require(RouteBuilder.build(from: place(a), to: place(b), startDate: Fixtures.autumn))
        return (custom, RouteBuilder.makeRoute(custom))
    }

    @Test("На каждой стоянке после старта кто-то встречает", arguments: [("Павлодар", "Алматы"), ("Шымкент", "Туркестан"), ("Актау", "Усть-Каменогорск")])
    func everyStop(_ from: String, _ to: String) throws {
        let (custom, shown) = try route(from, to)
        #expect(shown.stops.first?.character == nil)
        let people = shown.stops.dropFirst().map(\.character)
        #expect(people.allSatisfy { $0 != nil })
        // Соседи по пути не повторяются, а на коротком пути не повторяется никто.
        let ids = people.compactMap { $0?.id }
        #expect(zip(ids, ids.dropFirst()).allSatisfy { $0 != $1 })
        if ids.count <= 12 { #expect(Set(ids).count == ids.count) }
        // Тот же путь даёт тех же людей.
        #expect(RouteBuilder.makeRoute(custom).stops.map(\.character) == shown.stops.map(\.character))
    }

    @Test("На своём маршруте нет людей аула")
    func noAul() throws {
        let aul = Set(Routes.all.flatMap(\.stops).compactMap(\.character?.id))
        for (a, b) in [("Шымкент", "Жезказган"), ("Павлодар", "Алматы"), ("Актау", "Усть-Каменогорск")] {
            let (_, shown) = try route(a, b)
            #expect(shown.stops.allSatisfy { $0.character.map { !aul.contains($0.id) } ?? true })
        }
    }

    @Test("Заметки о дороге есть для любой местности и сезона")
    func trailNotes() {
        for terrain in [Terrain.river, .ruins, .mountains, .desert, .ford, .mausoleum, .pasture, .steppe, .town] {
            for season in [Season.winter, .spring, .summer, .autumn] {
                #expect(TrailNotes.notes(for: terrain, season: season).count >= 3, "\(terrain) \(season)")
            }
        }
        #expect(!TrailNotes.notes(for: .steppe, season: .winter).contains { $0.contains("Ковыль") || $0.contains("Суслик") })
    }
}

/// Звери и растения на стоянках своего маршрута.
@MainActor
struct StopNatureTests {
    private let routes = [("Павлодар", "Алматы"), ("Шымкент", "Жезказган"), ("Актау", "Усть-Каменогорск"), ("Петропавловск", "Уральск")]

    private func custom(_ a: String, _ b: String) throws -> CustomRoute {
        func place(_ ru: String) throws -> Place { try #require(PlaceStore.shared.places.first { $0.ru == ru && $0.rank <= 3 }, "нет пункта \(ru)") }
        return try #require(RouteBuilder.build(from: place(a), to: place(b), startDate: Fixtures.autumn))
    }

    @Test("На каждой стоянке трое, и все по сезону, местности и ареалу", arguments: [1, 4, 7, 10])
    func fitsSeasonAndRegion(_ month: Int) throws {
        for (a, b) in routes {
            let custom = try custom(a, b)
            let nature = RouteBuilder.stopNature(on: custom, saved: [:], date: Fixtures.date(2026, month, 15))
            for (i, ref) in custom.stops.enumerated() {
                let here = nature["c\(i)"] ?? []
                #expect(here.count == 3 && Set(here.map(\.id)).count == 3, "\(a)–\(b) \(Int(ref.km)) км \(ref.terrain): \(here.map(\.id))")
                #expect(here.allSatisfy { $0.about != nil && $0.fits(month: month, terrain: ref.terrain, at: ref.at) })
            }
        }
    }

    @Test("Сырдарьинский олень не живёт под Павлодаром, фламинго не прилетает зимой")
    func examples() throws {
        let deer = try #require(Encounters.byId["n-tugai-deer"]), flamingo = try #require(Encounters.byId["n-flamingo"])
        let pavlodar = GeoPoint(lat: 52.3, lon: 77), turkistan = GeoPoint(lat: 43.3, lon: 68.2), tengiz = GeoPoint(lat: 50.4, lon: 69)
        #expect(!deer.fits(month: 7, terrain: .river, at: pavlodar))
        #expect(deer.fits(month: 7, terrain: .river, at: turkistan))
        #expect(flamingo.fits(month: 7, terrain: .river, at: tengiz) && !flamingo.fits(month: 1, terrain: .river, at: tengiz))
    }

    @Test("Ареалы сходятся со справочниками", arguments: [
        ("n-pike", 7, Terrain.river, GeoPoint(lat: 52.3, lon: 77), GeoPoint(lat: 45.2, lon: 74.9)),         // есть в Иртыше, нет в дельте Или
        ("n-catfish", 7, .river, GeoPoint(lat: 45.2, lon: 74.9), GeoPoint(lat: 52.3, lon: 77)),             // наоборот
        ("n-kulan", 7, .desert, GeoPoint(lat: 44, lon: 78.5), GeoPoint(lat: 45, lon: 68)),                  // Алтын-Эмель, но не Бетпак-Дала
        ("n-bearded-vulture", 7, .mountains, GeoPoint(lat: 43.1, lon: 77), GeoPoint(lat: 49.2, lon: 86)),   // Тянь-Шань, но не Алтай
        ("n-reed-cat", 7, .river, GeoPoint(lat: 45.6, lon: 63.3), GeoPoint(lat: 45.2, lon: 74.9)),          // Сырдарья, но не Или
        ("n-beaver", 7, .river, GeoPoint(lat: 50, lon: 82.6), GeoPoint(lat: 49.8, lon: 73.1)),              // Иртыш, но не Нура
        ("n-demoiselle", 7, .steppe, GeoPoint(lat: 50.5, lon: 70), GeoPoint(lat: 43.6, lon: 52)),           // Коргалжын, но не Мангистау
        ("n-pelican", 7, .river, GeoPoint(lat: 50.4, lon: 69), GeoPoint(lat: 54.9, lon: 69.1)),             // Тенгиз, но не Петропавловск
    ])
    func ranges(id: String, month: Int, terrain: Terrain, home: GeoPoint, away: GeoPoint) throws {
        let e = try #require(Encounters.byId[id])
        #expect(e.fits(month: month, terrain: terrain, at: home) && !e.fits(month: month, terrain: terrain, at: away))
    }

    @Test("Соседние стоянки не повторяют друг друга, а длинный путь собирает десятки видов")
    func variety() throws {
        for (from, to) in routes {
            let custom = try custom(from, to)
            for month in [1, 7] {
                let stops = RouteBuilder.makeRoute(custom, date: Fixtures.date(2026, month, 1)).stops
                for (a, b) in zip(stops, stops.dropFirst()) {
                    #expect(Set(a.fauna.map(\.id)).isDisjoint(with: b.fauna.map(\.id)), "\(from)–\(to), месяц \(month): \(a.name) и \(b.name)")
                }
            }
        }
        let shown = RouteBuilder.makeRoute(try custom("Павлодар", "Алматы"), date: Fixtures.date(2026, 7, 1))
        #expect(Set(shown.stops.flatMap(\.fauna).map(\.id)).count >= 30)
    }

    @Test("Встреченное на стоянке не меняется с сезоном, впереди звери меняются, архив помнит своё")
    func remembersArrival() async throws {
        let dir = Fixtures.tempDirectory(), clock = TestClock(Fixtures.date(2026, 7, 1, 10))
        let engine = GameEngine(storeDirectory: dir, clock: { clock.now })
        await engine.load()
        await engine.startJourney(heroName: "Путник", customRoute: try custom("Павлодар", "Алматы"))
        engine.addDebugSteps(140_000) // 98 км: старт и две стоянки
        let reached = engine.reachedStops
        #expect(reached.count == 3 && engine.state?.stopNature.count == 3)
        let ahead = engine.route.stops.last?.fauna

        clock.now = Fixtures.date(2026, 12, 20, 10)
        await engine.syncSteps()
        #expect(Array(engine.reachedStops.prefix(3)).map(\.fauna) == reached.map(\.fauna))
        #expect(engine.route.stops.last?.fauna != ahead)
        #expect(engine.journalDays.last?.fauna.isEmpty == false)

        let again = GameEngine(storeDirectory: dir, clock: { clock.now })
        await again.load()
        #expect(again.route.stops.map(\.fauna) == engine.route.stops.map(\.fauna))

        let before = Array(again.reachedStops)
        await again.startJourney(heroName: "", customRoute: try custom("Шымкент", "Туркестан"))
        #expect(again.state?.history.first?.stopNature?.count == before.count)
        #expect(again.state?.stopNature.count == 1)
        clock.now = Fixtures.date(2027, 4, 1, 10)
        let archived = again.pastSegments[0].route.stops.prefix(before.count)
        #expect(archived.map(\.fauna) == before.map(\.fauna))
    }

    @Test("Архив и путь из сборки 7 читаются без нового поля")
    func oldSave() async throws {
        let clock = TestClock(Fixtures.autumn)
        let engine = GameEngine(storeDirectory: Fixtures.tempDirectory(), clock: { clock.now })
        await engine.load()
        await engine.startJourney(heroName: "Путник", customRoute: try custom("Шымкент", "Туркестан"))
        engine.addDebugSteps(80_000)
        await engine.startJourney(heroName: "", customRoute: try custom("Павлодар", "Алматы"))
        engine.addDebugSteps(80_000)

        let state = try #require(engine.state)
        let encoded = try JSONEncoder().encode(state)
        var json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json["stopNature"] = nil
        let history = try #require(json["history"] as? [[String: Any]])
        json["history"] = history.map { record in record.filter { $0.key != "stopNature" } }
        let dir = Fixtures.tempDirectory()
        try JSONSerialization.data(withJSONObject: json).write(to: dir.appendingPathComponent("ulykosh-state.json"))

        let updated = GameEngine(storeDirectory: dir, clock: { clock.now })
        await updated.load()
        #expect(updated.state?.damagedFields.isEmpty == true && updated.state?.history.count == 1)
        #expect(updated.pastSegments[0].route.stops.allSatisfy { $0.fauna.count == 3 })
        await updated.syncSteps()
        #expect(updated.state?.stopNature.count == updated.reachedStops.count)
    }
}
