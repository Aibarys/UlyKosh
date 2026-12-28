import Foundation
import Observation
import WidgetKit

struct ActiveEvent {
    let event: RouteEvent
    let startedAt: Date
    let startKm: Double
    let coveredKm: Double
    let daysLeft: Int

    var progress: Double { min(1, coveredKm / event.goalKm) }
}

@MainActor
@Observable
final class GameEngine {
    /// Путник идёт всегда, даже если хозяин сегодня не ходил: чуть-чуть, чтобы не было чувства вины.
    static let passiveKmPerDay = 0.5

    enum HealthStatus { case unknown, unavailable, requested }

    private(set) var state: GameState?
    private(set) var isLoading = true
    private(set) var healthStatus: HealthStatus = .unknown
    private(set) var lastSync: Date?
    var lastError: String?

    private let store: StateStore
    private let health = HealthKitStepSource()
    private let notifications = NotificationService.shared
    /// Текущее время; в тестах подменяется.
    let clock: () -> Date
    /// Канал уведомлений; в тестах перехватывается.
    var notify: (_ id: String, _ title: String, _ body: String) -> Void
    /// Шаги и километры по часам из «Здоровья» с указанного дня; в тестах подменяется. nil — «Здоровья» нет.
    var readHealth: ((_ from: Date) async throws -> (steps: [Date: Double], km: [Date: Double]))?
    /// В тестах отключает обращение к HealthKit и виджету.
    private let isolated: Bool

    init() {
        store = StateStore()
        clock = { .now }
        isolated = false
        notify = { id, title, body in NotificationService.shared.post(id: id, title: title, body: body) }
        if health.isAvailable {
            readHealth = { [health] start in
                async let steps = health.hourlySteps(from: start, to: .now)
                async let km = health.hourlyDistanceKm(from: start, to: .now)
                return try await (steps, km)
            }
        }
    }

    /// Изолированный движок для тестов: своя папка состояния, свои часы, без HealthKit.
    init(storeDirectory: URL, clock: @escaping () -> Date) {
        store = StateStore(directory: storeDirectory)
        self.clock = clock
        isolated = true
        notify = { _, _, _ in }
    }

    private var now: Date { clock() }

    /// Текущий маршрут; до старта — великое кочевье по сезону.
    var route: Route {
        if let s = state {
            if s.routeId == CustomRoute.routeId, let custom = s.customRoute { return customRoute(custom, nature: s.stopNature, date: now) }
            if let r = Routes.byId(s.routeId) { return r }
        }
        return Routes.forStart(now)
    }

    /// Готовый маршрут зависит от времени года и от того, кто уже встретился на стоянках.
    private struct RouteKey: Hashable {
        let custom: CustomRoute
        let nature: [String: [String]]
        let month: Int
    }

    @ObservationIgnored private var customCache: [RouteKey: Route] = [:]
    @ObservationIgnored private var cacheLanguage: String?

    private func customRoute(_ custom: CustomRoute, nature: [String: [String]], date: Date) -> Route {
        let key = RouteKey(custom: custom, nature: nature, month: Calendar.current.component(.month, from: date))
        let language = Bundle.main.preferredLocalizations.first
        if language != cacheLanguage { customCache = [:]; cacheLanguage = language }
        if let cached = customCache[key] { return cached }
        let built = RouteBuilder.makeRoute(custom, nature: nature, date: date)
        // На каждой новой стоянке ключ меняется, прежние варианты больше не нужны.
        if customCache.count > 30 { customCache = [:] }
        customCache[key] = built
        return built
    }

    /// Маршрут пути из архива.
    func route(of record: JourneyRecord) -> Route {
        if record.routeId == CustomRoute.routeId, let custom = record.customRoute {
            return customRoute(custom, nature: record.stopNature ?? [:], date: record.endedAt)
        }
        return Routes.byId(record.routeId) ?? Routes.all[0]
    }
    private var loaded = false
    private var suppressNotificationsOnce = false

    // MARK: - Жизненный цикл

    /// Вызывается и из App.init (в том числе при фоновом запуске системой), и из RootView. Выполняется один раз.
    func bootstrap() async {
        await load()
        startObservingIfPossible()
    }

    func load() async {
        guard !loaded else { return }
        switch store.load() {
        case .locked: return // Остаёмся на экране загрузки: первый запуск здесь показывать нельзя, он затёр бы путь.
        case .empty: state = nil
        case let .loaded(saved): state = saved
        }
        loaded = true
        isLoading = false
        if isolated { return }
        if !health.isAvailable {
            healthStatus = .unavailable
        } else if state?.healthRequested == true {
            healthStatus = .requested
        }
        if state != nil {
            // Повторный запрос ничего не показывает, если доступ уже определён, но подхватывает новые типы данных.
            if health.isAvailable, state?.healthRequested == true {
                try? await health.requestAuthorization()
            }
            await syncSteps()
        }
    }

    private func startObservingIfPossible() {
        guard state != nil, health.isAvailable, !isolated else { return }
        Task { await health.enableBackgroundDelivery() }
        health.startObserving { [weak self] in
            await self?.backgroundSync()
        }
    }

    private func backgroundSync() async {
        await load()
        await syncSteps()
    }

    static var defaultHeroName: String { String(localized: "Жолаушы") }

    /// Начинает путь: великое кочевье по сезону, выбранное кочевье или свой маршрут.
    /// Прежний путь уходит в архив, дневник и шаги остаются.
    func startJourney(heroName: String, routeId: String? = nil, customRoute: CustomRoute? = nil) async {
        let name = heroName.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = state
        var fresh = GameState(
            routeId: customRoute != nil ? CustomRoute.routeId : (routeId ?? Routes.forStart(now).id),
            heroName: name.isEmpty ? (previous?.heroName ?? Self.defaultHeroName) : name,
            startDate: Calendar.current.startOfDay(for: now),
            customRoute: customRoute
        )
        if let previous {
            fresh.strideMeters = previous.strideMeters
            fresh.healthRequested = previous.healthRequested
            fresh.journalStart = previous.journalStart
            fresh.healthSteps = previous.healthSteps
            fresh.healthDistanceKm = previous.healthDistanceKm
            fresh.hourlySteps = previous.hourlySteps
            fresh.debugSteps = previous.debugSteps
            fresh.debugHourlySteps = previous.debugHourlySteps
            fresh.weatherLog = previous.weatherLog
            fresh.dayNotes = previous.dayNotes
            fresh.encounters = previous.encounters
            fresh.history = previous.history
            if let record = archiveRecord(of: previous) { fresh.history.append(record) }
            // Шаги, сделанные сегодня до старта, остаются прежнему пути: новый начинается с нуля.
            fresh.startBaselineKm = Journal.walkedKm(on: DayKey.key(now), in: previous)
        }
        state = fresh
        persist()
        suppressNotificationsOnce = true
        guard !isolated else { evaluateAndNotify(); persist(); return }
        await requestHealthAccess()
        await notifications.requestAuthorization()
        startObservingIfPossible()
    }

    /// Запись прежнего пути для архива; путь, на котором не сделано ни шага, не сохраняется.
    private func archiveRecord(of s: GameState) -> JourneyRecord? {
        let km = min(rawKm(s), route.totalKm)
        guard s.finishedAt != nil || km >= 0.1 else { return nil }
        return JourneyRecord(
            id: UUID().uuidString,
            routeId: s.routeId,
            customRoute: s.customRoute,
            startDate: s.startDate,
            startBaselineKm: s.startBaselineKm,
            endedAt: s.finishedAt ?? now,
            km: s.finishedAt != nil ? route.totalKm : km,
            finished: s.finishedAt != nil,
            eventStatus: s.eventStatus,
            stopNature: s.stopNature)
    }

    func markFinishSeen() {
        guard state?.finishSeen == false else { return }
        state?.finishSeen = true
        persist()
    }

    func requestHealthAccess() async {
        guard health.isAvailable else {
            healthStatus = .unavailable
            return
        }
        do {
            try await health.requestAuthorization()
            healthStatus = .requested
            state?.healthRequested = true
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        await syncSteps()
    }

    func syncSteps() async {
        guard let snapshot = state else { return }
        if let readHealth {
            do {
                let data = try await readHealth(snapshot.journalStart)
                applyHealth(steps: data.steps, km: data.km)
                lastSync = .now
                lastError = nil
            } catch {
                // «Здоровье» не ответило, например телефон заблокирован. Прежние шаги остаются как были.
                lastError = error.localizedDescription
            }
        }
        evaluateAndNotify()
        persist()
    }

    func resetJourney() {
        state = nil
        store.clear()
        publishWidgetSnapshot()
    }

    // MARK: - Настройки и отладка

    func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, state?.heroName != trimmed else { return }
        state?.heroName = trimmed
        persist()
    }

    func setStride(_ meters: Double) {
        state?.strideMeters = meters
        evaluateAndNotify()
        persist()
        Task { await syncSteps() }
    }

    func addDebugSteps(_ steps: Int) {
        guard var current = state else { return }
        current.debugSteps[DayKey.key(now), default: 0] += steps
        var hours24 = current.debugHourlySteps[DayKey.key(now)] ?? Array(repeating: 0, count: 24)
        hours24[Calendar.current.component(.hour, from: now)] += steps
        current.debugHourlySteps[DayKey.key(now)] = hours24
        state = current
        evaluateAndNotify()
        persist()
    }

    // MARK: - Данные «Здоровья»

    struct DailyTotals {
        var steps: [String: Int] = [:]
        var km: [String: Double] = [:]
        var hourly: [String: [Int]] = [:]
    }

    /// Сводит почасовые итоги «Здоровья» в дневные шаги и километры.
    /// Расстояние берётся из «Здоровья». Если за час его нет или оно меньше половины того, что дали бы шаги
    /// (беговая дорожка, браслет без телефона), километры считаются по длине шага.
    static func aggregate(steps: [Date: Double], km: [Date: Double], stride: Double) -> DailyTotals {
        var totals = DailyTotals()
        for hour in Set(steps.keys).union(km.keys) {
            let dayKey = DayKey.key(hour)
            let stepsHere = steps[hour] ?? 0
            let distanceKm = km[hour] ?? 0
            let stepsKm = stepsHere * stride / 1000

            totals.steps[dayKey, default: 0] += Int(stepsHere.rounded())
            totals.km[dayKey, default: 0] += distanceKm < stepsKm / 2 ? stepsKm : distanceKm
            var hours24 = totals.hourly[dayKey] ?? Array(repeating: 0, count: 24)
            hours24[Calendar.current.component(.hour, from: hour)] += Int(stepsHere.rounded())
            totals.hourly[dayKey] = hours24
        }
        return totals
    }

    /// Записывает ответ «Здоровья» в состояние. Дни, которых в ответе нет, остаются как были: при отозванном доступе
    /// или доступе только за последние 30 дней HealthKit отдаёт не ошибку, а пустоту, и пройденный путь пропал бы.
    private func applyHealth(steps: [Date: Double], km: [Date: Double]) {
        guard var current = state else { return }
        let daily = Self.aggregate(steps: steps, km: km, stride: current.strideMeters)
        current.healthSteps.merge(daily.steps) { _, new in new }
        current.healthDistanceKm.merge(daily.km) { _, new in new }
        current.hourlySteps.merge(daily.hourly) { _, new in new }
        state = current
    }

    // MARK: - Дневник

    /// Записывает погоду, которую путник видел сегодня.
    func logWeather(_ note: WeatherNote) {
        guard state != nil else { return }
        state?.weatherLog[DayKey.key(now)] = note
        persist()
    }

    func setNote(_ text: String, for dayKey: String) {
        guard state != nil else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        state?.dayNotes[dayKey] = trimmed.isEmpty ? nil : trimmed
        persist()
    }

    /// Текущий путь как часть дневника.
    var currentSegment: JourneySegment? {
        guard let s = state else { return nil }
        return JourneySegment(id: "current", route: route, startDate: s.startDate, baselineKm: s.startBaselineKm,
                              endedAt: nil, capKm: route.totalKm, finishedAt: s.finishedAt, eventStatus: s.eventStatus)
    }

    /// Пути из архива, от старых к новым.
    var pastSegments: [JourneySegment] {
        (state?.history ?? []).map { r in
            JourneySegment(id: r.id, route: route(of: r), startDate: r.startDate, baselineKm: r.startBaselineKm,
                           endedAt: r.endedAt, capKm: r.km, finishedAt: r.finished ? r.endedAt : nil, eventStatus: r.eventStatus)
        }
    }

    /// Дни дневника от сегодняшнего к первому, через все пути.
    var journalDays: [JournalDay] {
        guard let s = state else { return [] }
        return Journal.days(state: s, segments: pastSegments + [currentSegment].compactMap { $0 }, today: now, passivePerDay: Self.passiveKmPerDay)
    }

    /// Итоги путей: текущий первым, дальше архив от новых к старым.
    var journeySummaries: [JourneySummary] {
        guard let s = state else { return [] }
        return ([currentSegment].compactMap { $0 } + pastSegments.reversed()).map {
            Journal.summary(of: $0, state: s, today: now, passivePerDay: Self.passiveKmPerDay)
        }
    }

    /// Итоги текущего пути (для экрана финиша).
    var currentSummary: JourneySummary? {
        guard let s = state, let seg = currentSegment else { return nil }
        return Journal.summary(of: seg, state: s, today: now, passivePerDay: Self.passiveKmPerDay)
    }

    /// Где сейчас путник на местности.
    var currentCoordinate: GeoPoint { route.coordinate(atKm: totalKm) }

    /// Пункт, откуда продолжать: после финиша — конечная точка, в пути — ближайший к путнику населённый пункт.
    var continuePlace: Place? {
        if isFinished, let custom = state?.customRoute, let place = PlaceStore.shared.place(custom.toId) { return place }
        return PlaceStore.shared.nearest(to: currentCoordinate)
    }

    var journalStats: JournalStats { Journal.stats(journalDays) }

    #if DEBUG
    /// Отладка (`-journalDemo`): переносит старт на 10 дней назад и заполняет дни шагами, погодой и заметками.
    func seedJournalDemo() {
        guard var s = state else { return }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        s.startDate = cal.date(byAdding: .day, value: -9, to: today) ?? today
        s.journalStart = min(s.journalStart, s.startDate)
        s.startBaselineKm = 0
        s.debugSteps = [:]
        s.debugHourlySteps = [:]
        let totals = [7_200, 11_500, 3_100, 9_800, 14_300, 6_400, 0, 8_900, 12_700, 4_200]
        let weather = [("sun.max", "clear", 14.0), ("cloud.sun", "partlyCloudy", 11.0), ("cloud.rain", "rain", 7.0),
                       ("cloud", "cloudy", 9.0), ("wind", "windy", 6.0), ("cloud.fog", "foggy", 4.0),
                       ("cloud.drizzle", "drizzle", 5.0), ("sun.max", "clear", 12.0), ("cloud.sun", "mostlyClear", 13.0), ("cloud", "cloudy", 10.0)]
        let shape = [0, 0, 0, 0, 0, 0, 1, 4, 9, 5, 3, 2, 6, 3, 2, 2, 3, 6, 10, 8, 4, 2, 0, 0]
        let weight = Double(shape.reduce(0, +))
        for i in 0..<10 {
            guard let date = cal.date(byAdding: .day, value: i, to: s.startDate) else { continue }
            let key = DayKey.key(date)
            let hourly = shape.map { Int(Double(totals[i]) * Double($0) / weight) }
            s.debugSteps[key] = hourly.reduce(0, +)
            s.debugHourlySteps[key] = hourly
            let w = weather[i]
            s.weatherLog[key] = WeatherNote(temperature: w.2, condition: w.1, symbol: w.0, place: "Павлодар")
        }
        s.dayNotes[DayKey.key(s.startDate)] = "Вышел из дома рано, по набережной Иртыша."
        if let d = cal.date(byAdding: .day, value: 4, to: s.startDate) { s.dayNotes[DayKey.key(d)] = "Длинная прогулка после работы." }
        state = s
        suppressNotificationsOnce = true
        evaluateAndNotify()
        persist()
    }
    #endif

    // MARK: - Производные величины

    /// Километры за день: расстояние из «Здоровья», а если его за этот день нет — шаги × длина шага.
    /// Отладочные шаги всегда добавляются через длину шага.
    private static func walkedKm(on key: String, in s: GameState) -> Double { Journal.walkedKm(on: key, in: s) }

    /// Километры текущего пути без ограничения длиной маршрута: шаги с дня старта (без засчитанных прежнему пути) и полкилометра в день.
    private func rawKm(_ s: GameState) -> Double {
        let startKey = DayKey.key(s.startDate)
        let keys = Set(s.healthSteps.keys).union(s.healthDistanceKm.keys).union(s.debugSteps.keys).filter { $0 >= startKey }
        let walked = keys.reduce(0.0) { sum, key in
            sum + max(0, Self.walkedKm(on: key, in: s) - (key == startKey ? s.startBaselineKm : 0))
        }
        return walked + Double(daysElapsed(s)) * Self.passiveKmPerDay
    }

    /// Есть ли за сегодня данные о расстоянии из «Здоровья».
    var usesHealthDistance: Bool {
        guard let s = state else { return false }
        return (s.healthDistanceKm[DayKey.key(now)] ?? 0) > 0
    }

    private func daysElapsed(_ s: GameState) -> Int {
        let today = Calendar.current.startOfDay(for: now)
        return max(0, Calendar.current.dateComponents([.day], from: s.startDate, to: today).day ?? 0)
    }

    var totalKm: Double {
        guard let s = state else { return 0 }
        return min(rawKm(s), route.totalKm)
    }

    var dayNumber: Int { (state.map(daysElapsed) ?? 0) + 1 }

    var stepsToday: Int {
        guard let s = state else { return 0 }
        let key = DayKey.key(now)
        return (s.healthSteps[key] ?? 0) + (s.debugSteps[key] ?? 0)
    }

    var kmToday: Double {
        guard let s = state else { return 0 }
        return Self.walkedKm(on: DayKey.key(now), in: s)
    }

    var reachedStops: [Stop] { route.stops.filter { $0.km <= totalKm } }
    var currentStop: Stop { reachedStops.last ?? route.stops[0] }
    var nextStop: Stop? { route.stops.first { $0.km > totalKm } }
    var kmToNextStop: Double { nextStop.map { $0.km - totalKm } ?? 0 }

    var segmentProgress: Double {
        guard let next = nextStop else { return 1 }
        let from = currentStop.km
        return (totalKm - from) / (next.km - from)
    }

    var isFinished: Bool { state?.finishedAt != nil }

    // MARK: - Дневник

    /// Люди, встреченные на пройденных стоянках.
    var metPeople: [Character] { reachedStops.compactMap(\.character) }

    /// Звери и растения пройденных стоянок без повторов.
    var seenFauna: [Fauna] {
        var seen: [Fauna] = []
        for f in reachedStops.flatMap(\.fauna) where !seen.contains(where: { $0.name == f.name }) { seen.append(f) }
        return seen
    }

    var completedEvents: [RouteEvent] {
        route.events.filter { if case .completed = status(of: $0) { return true } else { return false } }
    }

    func status(of event: RouteEvent) -> EventStatus? { state?.eventStatus[event.id] }

    var activeEvent: ActiveEvent? {
        guard let s = state else { return nil }
        for event in route.events {
            if case let .active(startedAt, startKm) = s.eventStatus[event.id] {
                let deadline = startedAt.addingTimeInterval(Double(event.days) * 86_400)
                let secondsLeft = deadline.timeIntervalSince(now)
                return ActiveEvent(
                    event: event,
                    startedAt: startedAt,
                    startKm: startKm,
                    coveredKm: max(0, rawKm(s) - startKm),
                    daysLeft: max(0, Int((secondsLeft / 86_400).rounded(.up)))
                )
            }
        }
        return nil
    }

    /// Стоянка, к которой идёт путник; после финиша — последняя.
    var targetStop: Stop { nextStop ?? currentStop }

    var sceneTerrain: Terrain { targetStop.terrain }
    var regionName: String { targetStop.region }

    var trailNote: String {
        let notes = route.isCustom ? TrailNotes.notes(for: targetStop.terrain, season: .current(now)) : targetStop.trailNotes
        guard !notes.isEmpty else { return "" }
        return notes[(dayNumber + reachedStops.count) % notes.count]
    }

    /// Погода активного испытания; реальная погода подмешивается на экране.
    var eventWeather: SceneWeather? { activeEvent?.event.weather }

    /// Кого и что путник встретил сегодня: природа, потом дорога.
    var encountersToday: [Encounter] {
        state.map { Journal.encounters(on: DayKey.key(now), in: $0) } ?? []
    }

    /// Сколько ещё пройти сегодня до следующей встречи; nil — все встречи дня уже были.
    var kmToNextEncounter: Double? {
        let met = Set(encountersToday.map(\.kind))
        return Encounter.Kind.allCases.first { !met.contains($0) }.map { max(0, $0.km - kmToday) }
    }

    // MARK: - Внутреннее

    private func evaluateAndNotify() {
        let before = state
        evaluate()
        guard var current = state else { return }
        let newKm = min(rawKm(current), route.totalKm)
        // Стоянки сравниваем не с прошлым состоянием (шаги в него уже записаны), а с километражем последнего уведомления.
        let oldKm = current.lastNotifiedKm ?? newKm
        // Назад не сдвигаем: если километры уточнились в меньшую сторону, о той же стоянке второй раз не сообщаем.
        current.lastNotifiedKm = max(oldKm, newKm)
        state = current
        if suppressNotificationsOnce {
            suppressNotificationsOnce = false
            return
        }
        notifyTransitions(from: before, to: current, oldKm: oldKm, newKm: newKm)
    }

    /// Сравнивает состояние до и после пересчёта и шлёт уведомления о том, что изменилось в пути.
    private func notifyTransitions(from old: GameState?, to new: GameState, oldKm: Double, newKm: Double) {
        guard let old else { return }

        let reached = route.stops.filter { $0.km > 0 && $0.km > oldKm && $0.km <= newKm }
        if reached.count == 1, let stop = reached.first {
            let body = stop.character.map { String(localized: "Здесь вас встречает \($0.name), \($0.role.lowercased()). \(stop.subtitle).") } ?? stop.subtitle
            notify("stop-\(stop.id)", String(localized: "Вы дошли до: \(stop.name)"), body)
        } else if reached.count > 1, let last = reached.last {
            notify("stop-\(last.id)", String(localized: "Пройдено стоянок: \(reached.count)"), String(localized: "Последняя: \(last.name). Загляните в дневник."))
        }

        for event in route.events {
            let was = old.eventStatus[event.id]
            let now = new.eventStatus[event.id]
            switch (was, now) {
            case (.none, .some(.active)):
                notify("event-\(event.id)-start", event.title, String(localized: "\(event.description) Нужно пройти \(Fmt.km(event.goalKm)) км за \(Fmt.days(event.days))."))
            case (.some(.active), .some(.completed)):
                notify("event-\(event.id)-done", String(localized: "\(event.title): испытание пройдено"), event.rewardText)
            case (.some(.active), .some(.failed)):
                notify("event-\(event.id)-fail", String(localized: "\(event.title) позади"), String(localized: "Не успели, но путник справился. Записи в дневнике не будет, дорога продолжается."))
            default:
                break
            }
        }

        // Одно уведомление в день, о встрече на дороге. Зверя путник замечает молча, прошлые дни дописываются тоже молча.
        let today = DayKey.key(now)
        let known = Set(old.encounters[today] ?? [])
        if let met = Journal.encounters(on: today, in: new).first(where: { $0.kind == .road && !known.contains($0.id) }) {
            notify("encounter-\(today)", String(localized: "Встреча в пути: \(met.title)"), met.text)
        }

        if old.finishedAt == nil, new.finishedAt != nil {
            notify("finish", String(localized: "Путь пройден!"), route.outro)
        }
    }

    private func evaluate() {
        guard var s = state else { return }
        let km = rawKm(s)
        let now = self.now

        for event in route.events {
            switch s.eventStatus[event.id] {
            case .none:
                if km >= event.triggerKm, s.finishedAt == nil {
                    s.eventStatus[event.id] = .active(startedAt: now, startKm: km)
                }
            case let .active(startedAt, startKm):
                if km - startKm >= event.goalKm {
                    s.eventStatus[event.id] = .completed(at: now)
                } else if now.timeIntervalSince(startedAt) > Double(event.days) * 86_400 {
                    s.eventStatus[event.id] = .failed(at: now)
                }
            default:
                break
            }
        }

        if km >= route.totalKm, s.finishedAt == nil {
            s.finishedAt = now
        }
        let segment = JourneySegment(id: "current", route: route, startDate: s.startDate, baselineKm: s.startBaselineKm,
                                     endedAt: nil, capKm: route.totalKm, finishedAt: s.finishedAt, eventStatus: s.eventStatus)
        let days = Journal.progress(of: segment, state: s, today: now, passivePerDay: Self.passiveKmPerDay)
        addEncounters(to: &s, days: days)
        rememberStopNature(in: &s, days: days)
        state = s
    }

    /// Дописывает встречи за последнюю неделю текущего пути: шаги с часов и из фона приходят с опозданием.
    /// Уже случившиеся встречи не меняются и не пропадают, даже если километры дня уточнились в меньшую сторону.
    private func addEncounters(to s: inout GameState, days: [Journal.SegmentDay]) {
        let route = self.route
        var lastSeen: [String: String] = [:]
        for (key, ids) in s.encounters {
            for id in ids { lastSeen[id] = max(lastSeen[id] ?? "", key) }
        }
        for day in days.suffix(7) {
            let walked = Self.walkedKm(on: day.key, in: s)
            let terrain = (route.stops.first { $0.km > day.total } ?? route.stops.last)?.terrain ?? .steppe
            for kind in Encounter.Kind.allCases where walked >= kind.km {
                guard !Journal.encounters(on: day.key, in: s).contains(where: { $0.kind == kind }),
                      let met = Encounters.pick(kind, on: day.date, terrain: terrain, at: route.coordinate(atKm: day.total), lastSeen: lastSeen) else { continue }
                s.encounters[day.key, default: []].append(met.id)
                lastSeen[met.id] = max(lastSeen[met.id] ?? "", day.key)
            }
        }
    }

    /// Запоминает, кто встретился на новых стоянках, по дню прихода: дальше запись не меняется вместе с сезоном.
    private func rememberStopNature(in s: inout GameState, days: [Journal.SegmentDay]) {
        guard s.routeId == CustomRoute.routeId, let custom = s.customRoute else { return }
        var arrivals: [String: Date] = [:]
        for day in days {
            for stop in day.stops where s.stopNature[stop.id] == nil { arrivals[stop.id] = day.date }
        }
        guard !arrivals.isEmpty else { return }
        let nature = RouteBuilder.stopNature(on: custom, saved: s.stopNature, arrivals: arrivals, date: now)
        for id in arrivals.keys { s.stopNature[id] = nature[id, default: []].map(\.id) }
    }

    private func persist() {
        if let s = state { store.save(s) }
        publishWidgetSnapshot()
    }

    /// Складывает срез прогресса в общий контейнер и просит систему обновить виджеты.
    private func publishWidgetSnapshot() {
        if let s = state {
            WidgetSnapshot(
                aulName: s.heroName,
                routeTitle: route.title,
                dayNumber: dayNumber,
                kmToday: kmToday,
                kmTotal: totalKm,
                routeTotalKm: route.totalKm,
                stepsToday: stepsToday,
                nextStopName: nextStop?.name,
                kmToNextStop: kmToNextStop,
                regionName: regionName,
                isFinished: isFinished,
                updatedAt: now
            ).save()
        } else {
            WidgetSnapshot.clear()
        }
        if !isolated { WidgetCenter.shared.reloadAllTimelines() }
    }
}
