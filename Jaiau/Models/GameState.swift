import Foundation

enum EventStatus: Codable, Hashable {
    case active(startedAt: Date, startKm: Double)
    case completed(at: Date)
    case failed(at: Date)
}

/// Погода дня для дневника.
struct WeatherNote: Codable, Hashable {
    var temperature: Double
    var condition: String
    var symbol: String
    var place: String?
}

/// Пройденный или оставленный путь в архиве. Шаги по дням хранятся общие, здесь только рамки пути.
struct JourneyRecord: Codable, Identifiable, Hashable {
    var id: String
    var routeId: String
    var customRoute: CustomRoute?
    /// Начало дня старта.
    var startDate: Date
    /// Километры дня старта, засчитанные предыдущему пути.
    var startBaselineKm: Double
    /// Когда путь закончился: дошли до конца или свернули.
    var endedAt: Date
    /// Сколько км пройдено по этому пути.
    var km: Double
    var finished: Bool
    var eventStatus: [String: EventStatus]
    /// Кто встретился на стоянках. nil у путей, ушедших в архив до появления этого поля: иначе весь архив не прочитался бы.
    var stopNature: [String: [String]]?
}

/// Всё, что нужно сохранить между запусками. Километры не хранятся, а считаются из шагов.
struct GameState: Codable {
    var routeId: String
    /// Имя путника. В файле лежит под старым ключом aulName, чтобы старые сохранения читались.
    var heroName: String
    var startDate: Date
    /// Запасной коэффициент: используется только для дней без данных о расстоянии и для отладочных шагов.
    var strideMeters: Double = 0.7
    /// Шаги по дням из HealthKit, ключ — "yyyy-MM-dd".
    var healthSteps: [String: Int] = [:]
    /// Километры по дням из «Здоровья». Часы, где расстояния нет, посчитаны по длине шага.
    var healthDistanceKm: [String: Double] = [:]
    /// Шаги, добавленные вручную в отладочном режиме.
    var debugSteps: [String: Int] = [:]
    var eventStatus: [String: EventStatus] = [:]
    var finishedAt: Date?
    /// Свой маршрут из точки А в точку Б, если выбран.
    var customRoute: CustomRoute?
    /// HealthKit не сообщает статус чтения, поэтому запоминаем сами, что диалог уже показывали.
    var healthRequested: Bool = false
    /// Километраж, по которому уже отправлены уведомления о стоянках. nil — ещё не инициализирован.
    var lastNotifiedKm: Double?
    /// Первый день дневника: с него читаются шаги, сколько бы путей ни сменилось.
    var journalStart: Date
    /// Километры дня старта, которые засчитаны предыдущему пути (новый путь начинается с нуля).
    var startBaselineKm: Double = 0
    /// Итоги пройденного пути уже показаны.
    var finishSeen: Bool = false
    /// Прошлые пути, от старых к новым.
    var history: [JourneyRecord] = []
    /// Шаги по часам для дневника: день → 24 значения.
    var hourlySteps: [String: [Int]] = [:]
    /// Отладочные шаги по часам (хранятся отдельно, чтобы синхронизация со «Здоровьем» их не стирала).
    var debugHourlySteps: [String: [Int]] = [:]
    /// Погода, которую путник видел в этот день.
    var weatherLog: [String: WeatherNote] = [:]
    /// Заметки пользователя по дням.
    var dayNotes: [String: String] = [:]
    /// Встречи дня: день → id из `Encounters`. Тексты берутся из каталога на текущем языке.
    var encounters: [String: [String]] = [:]
    /// Звери и растения пройденных стоянок своего маршрута: id стоянки → id из `Encounters`.
    var stopNature: [String: [String]] = [:]
    /// Поля, которые не прочитались из файла и заменены значениями по умолчанию. В файл не пишется.
    private(set) var damagedFields: [String] = []

    enum CodingKeys: String, CodingKey {
        case routeId, heroName = "aulName", startDate, strideMeters, healthSteps, healthDistanceKm,
             debugSteps, eventStatus, finishedAt, customRoute, healthRequested, lastNotifiedKm,
             hourlySteps, debugHourlySteps, weatherLog, dayNotes, encounters, stopNature, journalStart, startBaselineKm, finishSeen, history
    }

    init(routeId: String, heroName: String, startDate: Date, customRoute: CustomRoute? = nil) {
        self.routeId = routeId
        self.heroName = heroName
        self.startDate = startDate
        self.journalStart = startDate
        self.customRoute = customRoute
    }

    // Терпимое декодирование: ни новое поле, ни одно испорченное не должны стоить пользователю всего дневника.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var damaged: [String] = []
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            do {
                return try c.decodeIfPresent(T.self, forKey: key) ?? fallback
            } catch {
                damaged.append(key.stringValue)
                return fallback
            }
        }

        routeId = try c.decode(String.self, forKey: .routeId)
        heroName = try c.decode(String.self, forKey: .heroName)
        startDate = try c.decode(Date.self, forKey: .startDate)
        strideMeters = read(.strideMeters, 0.7)
        healthSteps = read(.healthSteps, [:])
        healthDistanceKm = read(.healthDistanceKm, [:])
        debugSteps = read(.debugSteps, [:])
        eventStatus = read(.eventStatus, [:])
        finishedAt = read(.finishedAt, nil)
        customRoute = read(.customRoute, nil)
        healthRequested = read(.healthRequested, false)
        lastNotifiedKm = read(.lastNotifiedKm, nil)
        hourlySteps = read(.hourlySteps, [:])
        journalStart = read(.journalStart, startDate)
        startBaselineKm = read(.startBaselineKm, 0)
        finishSeen = read(.finishSeen, false)
        history = read(.history, [])
        debugHourlySteps = read(.debugHourlySteps, [:])
        weatherLog = read(.weatherLog, [:])
        dayNotes = read(.dayNotes, [:])
        encounters = read(.encounters, [:])
        stopNature = read(.stopNature, [:])
        damagedFields = damaged
    }
}

enum DayKey {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = .current
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func key(_ date: Date) -> String { formatter.string(from: date) }
    static func date(_ key: String) -> Date? { formatter.date(from: key) }
}
