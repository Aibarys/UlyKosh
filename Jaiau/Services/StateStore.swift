import Foundation

/// Сохраняет состояние игры в JSON-файл. По умолчанию в Application Support, в тестах — во временную папку.
///
/// Рядом лежит резервная копия: она обновляется при каждом запуске, когда основной файл прочитался целиком.
/// Повреждённый файл не затирается, а откладывается в сторону.
struct StateStore {
    enum LoadResult {
        /// Сохранения нет: первый запуск или сброс.
        case empty
        case loaded(GameState)
        /// Файл есть, но сейчас не читается, например телефон перезагрузили и ещё не разблокировали. Нужно повторить позже.
        case locked
    }

    // Имя файла осталось от прежнего названия: с другим именем приложение не найдёт сохранённый путь.
    private static let name = "ulykosh-state"
    private let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private var url: URL { directory.appendingPathComponent("\(Self.name).json") }
    private var backupURL: URL { directory.appendingPathComponent("\(Self.name).backup.json") }

    func load() -> LoadResult {
        let main: Data?
        let backup: Data?
        do {
            main = try read(url)
            backup = try read(backupURL)
        } catch {
            return .locked
        }

        let state = main.flatMap(decode)
        if let main, let state, state.damagedFields.isEmpty {
            try? main.write(to: backupURL, options: .atomic)
            return .loaded(state)
        }
        if main != nil { setAsideDamagedFile() }

        // Целая копия лучше частично прочитанного файла: шаги всё равно перечитаются из «Здоровья».
        let saved = backup.flatMap(decode)
        if let saved, saved.damagedFields.isEmpty { return .loaded(saved) }
        if let best = state ?? saved { return .loaded(best) }
        return .empty
    }

    func save(_ state: GameState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Удаляет сохранение вместе с резервной и отложенными копиями.
    func clear() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix(Self.name + ".") {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// nil — файла нет; ошибка — файл есть, но прочитать его нельзя.
    private func read(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private func decode(_ data: Data) -> GameState? {
        try? JSONDecoder().decode(GameState.self, from: data)
    }

    private func setAsideDamagedFile() {
        let stamp = Int(Date().timeIntervalSince1970)
        try? FileManager.default.copyItem(at: url, to: directory.appendingPathComponent("\(Self.name).damaged-\(stamp).json"))
    }
}
