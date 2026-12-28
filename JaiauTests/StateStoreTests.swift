import Foundation
import Testing
@testable import Jaiau

/// Повреждённое или недоступное сохранение не должно стоить пользователю дневника.
@MainActor
struct StateStoreTests {
    let dir = Fixtures.tempDirectory()
    let clock = TestClock(Fixtures.autumn)
    var file: URL { dir.appendingPathComponent("ulykosh-state.json") }
    var backup: URL { dir.appendingPathComponent("ulykosh-state.backup.json") }
    var today: String { DayKey.key(clock.now) }

    func launch() async -> GameEngine {
        let c = clock
        let engine = GameEngine(storeDirectory: dir, clock: { c.now })
        await engine.load()
        return engine
    }

    /// Путь с заметкой, как после обычного дня.
    func journeyWithNote() async {
        let engine = await launch()
        await engine.startJourney(heroName: "Ерлан")
        engine.addDebugSteps(5_000)
        engine.setNote("Заметка", for: today)
    }

    func corrupt(_ url: URL, _ old: String, _ new: String) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains(old))
        try text.replacingOccurrences(of: old, with: new).write(to: url, atomically: true, encoding: .utf8)
    }

    func damagedCopies() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".damaged-") }
    }

    @Test("Одно испорченное поле: остальное читается, исходный файл отложен")
    func oneBadField() async throws {
        await journeyWithNote()
        try corrupt(file, "\"finishSeen\":false", "\"finishSeen\":\"x\"")
        let engine = await launch()
        #expect(engine.state?.heroName == "Ерлан")
        #expect(engine.state?.dayNotes[today] == "Заметка")
        #expect(engine.stepsToday == 5_000)
        #expect(try damagedCopies().count == 1)
    }

    @Test("Файл испорчен целиком: путь берётся из резервной копии")
    func brokenFileUsesBackup() async throws {
        await journeyWithNote()
        _ = await launch() // Удачный запуск обновляет копию.
        #expect(FileManager.default.fileExists(atPath: backup.path))
        try Data("{\"routeId\":".utf8).write(to: file)
        let engine = await launch()
        #expect(engine.state?.heroName == "Ерлан")
        #expect(engine.state?.dayNotes[today] == "Заметка")
        #expect(try damagedCopies().count == 1)
        // Следующий запуск уже читает восстановленный файл.
        #expect(await launch().state?.dayNotes[today] == "Заметка")
        #expect(try damagedCopies().count == 1)
    }

    @Test("Основной файл пропал, копия осталась: путь восстановлен")
    func missingFileUsesBackup() async throws {
        await journeyWithNote()
        _ = await launch()
        try FileManager.default.removeItem(at: file)
        #expect(await launch().state?.dayNotes[today] == "Заметка")
    }

    @Test("Прочитать нечего: первый запуск, но испорченный файл сохранён")
    func brokenWithoutBackup() async throws {
        try Data("мусор".utf8).write(to: file)
        let engine = await launch()
        #expect(engine.state == nil)
        #expect(!engine.isLoading)
        await engine.startJourney(heroName: "Новый")
        let copy = try #require(try damagedCopies().first)
        #expect(try String(contentsOf: dir.appendingPathComponent(copy), encoding: .utf8) == "мусор")
    }

    @Test("Файл временно недоступен: ждём, а не показываем первый запуск")
    func lockedFile() async throws {
        await journeyWithNote()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let engine = await launch()
        #expect(engine.isLoading)
        #expect(engine.state == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await engine.load()
        #expect(!engine.isLoading)
        #expect(engine.state?.dayNotes[today] == "Заметка")
    }

    @Test("Сброс удаляет и резервную, и отложенные копии")
    func resetRemovesCopies() async throws {
        await journeyWithNote()
        try corrupt(file, "\"finishSeen\":false", "\"finishSeen\":\"x\"")
        _ = await launch()
        let engine = await launch()
        engine.resetJourney()
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        #expect(await launch().state == nil)
    }
}
