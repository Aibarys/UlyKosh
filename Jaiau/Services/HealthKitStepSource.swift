import Foundation
import HealthKit

/// Читает из HealthKit шаги и пройденное расстояние по часам — те же итоги, что показывает «Здоровье».
final class HealthKitStepSource {
    private let store = HKHealthStore()
    private let stepType = HKQuantityType(.stepCount)
    private let distanceType = HKQuantityType(.distanceWalkingRunning)
    private var observerQueries: [HKObserverQuery] = []

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAuthorization() async throws {
        guard isAvailable else { return }
        try await store.requestAuthorization(toShare: [], read: [stepType, distanceType])
    }

    /// Просим систему будить приложение, когда появляются новые данные. Для шагов и дистанции минимум раз в час.
    func enableBackgroundDelivery() async {
        guard isAvailable else { return }
        try? await store.enableBackgroundDelivery(for: stepType, frequency: .hourly)
        try? await store.enableBackgroundDelivery(for: distanceType, frequency: .hourly)
    }

    /// Наблюдатель срабатывает и в фоне, и когда приложение открыто. `handler` должен закончить работу до вызова completion.
    func startObserving(_ handler: @escaping @Sendable () async -> Void) {
        guard isAvailable, observerQueries.isEmpty else { return }
        for type in [stepType, distanceType] {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, completion, error in
                guard error == nil else {
                    completion()
                    return
                }
                Task {
                    await handler()
                    completion()
                }
            }
            observerQueries.append(query)
            store.execute(query)
        }
    }

    /// Шаги по часам. Если прогулку записали несколько устройств, «Здоровье» само убирает повторы.
    func hourlySteps(from start: Date, to end: Date) async throws -> [Date: Double] {
        try await hourlySums(of: stepType, unit: .count(), from: start, to: end)
    }

    /// Километры по часам.
    func hourlyDistanceKm(from start: Date, to end: Date) async throws -> [Date: Double] {
        try await hourlySums(of: distanceType, unit: .meterUnit(with: .kilo), from: start, to: end)
    }

    private func hourlySums(of type: HKQuantityType, unit: HKUnit, from start: Date, to end: Date) async throws -> [Date: Double] {
        guard isAvailable else { return [:] }
        let anchor = Calendar.current.startOfDay(for: start)
        let predicate = HKQuery.predicateForSamples(withStart: anchor, end: end, options: .strictStartDate)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: anchor,
                intervalComponents: DateComponents(hour: 1)
            )
            query.initialResultsHandler = { _, collection, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                var result: [Date: Double] = [:]
                collection?.enumerateStatistics(from: anchor, to: end) { stats, _ in
                    let value = stats.sumQuantity()?.doubleValue(for: unit) ?? 0
                    if value > 0 { result[stats.startDate] = value }
                }
                continuation.resume(returning: result)
            }
            store.execute(query)
        }
    }
}
