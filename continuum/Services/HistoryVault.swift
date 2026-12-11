import Foundation
import SwiftData

// MARK: - A second copy of everyone's history
//
// The SwiftData store mirrors iCloud, and iOS empties that store when someone
// signs out of iCloud or switches it off for the app. Days that never synced
// are gone for good. So the app keeps its own copy in a plain file, outside
// the store, the app group and CloudKit. The copy only shrinks when a person
// removes something; anything else missing from the store is a loss, and the
// home screen offers it back.

/// One habit as the vault keeps it.
struct VaultHabit: Codable, Equatable {
    var id: UUID
    var name: String
    var createdAt: Date
    var order: Int?
    var days: Set<Int>
    var frozenDays: Set<Int> = []
    var reminderEnabled = false
    var reminderHour = 9
    var reminderMinute = 0
    var graduatedAt: Date?
    var archivedAt: Date?
}

/// Pure rules, so they can be tested without a store.
enum VaultRules {
    /// What the store has lost: habits that are gone, and days gone from
    /// habits still there. `removed` is the days un-marked on purpose, on any
    /// device (the ledger's tombstones), with `CompletionLedger.deletedHabit`
    /// among them when the whole habit was. `days` holds only the missing ones.
    static func missing(vault: [VaultHabit], live: [VaultHabit], removed: [UUID: Set<Int>]) -> [VaultHabit] {
        let liveDays = Dictionary(live.map { ($0.id, $0.days) }, uniquingKeysWith: { $0.union($1) })
        return vault.compactMap { kept in
            if removed[kept.id]?.contains(CompletionLedger.deletedHabit) == true { return nil }
            var lost = kept
            lost.days = kept.days.subtracting(liveDays[kept.id] ?? []).subtracting(removed[kept.id] ?? [])
            return lost.days.isEmpty ? nil : lost
        }
    }

    /// The vault brought up to date: everything live, plus whatever is missing.
    static func merged(vault: [VaultHabit], live: [VaultHabit], removed: [UUID: Set<Int>]) -> [VaultHabit] {
        let lost = Dictionary(missing(vault: vault, live: live, removed: removed).map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        let liveIDs = Set(live.map(\.id))
        return live.map { habit in
            var habit = habit
            habit.days.formUnion(lost[habit.id]?.days ?? [])
            return habit
        } + vault.filter { !liveIDs.contains($0.id) && lost[$0.id] != nil }
    }
}

@MainActor
final class HistoryVault {
    static let shared = HistoryVault(file: URL.applicationSupportDirectory.appending(path: "history-vault.json"))

    private let file: URL
    /// The vault as it was before the last removal, in case that was a mistake.
    private var previousFile: URL { file.deletingPathExtension().appendingPathExtension("previous.json") }

    init(file: URL) {
        self.file = file
    }

    /// Update the copy from the store; returns what the store has lost.
    func check(in context: ModelContext) -> [VaultHabit] {
        // A failed fetch says nothing about what's there
        guard let (live, removed) = try? snapshot(context), let vault = load() else { return [] }
        let merged = VaultRules.merged(vault: vault, live: live, removed: removed)
        if merged != vault || !FileManager.default.fileExists(atPath: file.path) { save(merged) }
        return VaultRules.missing(vault: merged, live: live, removed: removed)
    }

    /// Put missing habits and days back, with marks so they sync. The marks
    /// are dated long ago: a day un-marked on another device since stays so.
    func restore(_ lost: [VaultHabit], in context: ModelContext) {
        guard let habits = try? context.fetch(FetchDescriptor<Habit>()) else { return }
        for kept in lost {
            let habit = habits.first { $0.id == kept.id } ?? {
                // The original may still be in iCloud, or another device may
                // restore too. Dedupe needs the copies to differ, or each
                // device could keep its own and delete the other's.
                let new = Habit(id: kept.id, name: kept.name,
                                createdAt: kept.createdAt.addingTimeInterval(.random(in: 0.01...60)), order: kept.order,
                                reminderEnabled: kept.reminderEnabled, reminderHour: kept.reminderHour,
                                reminderMinute: kept.reminderMinute)
                new.graduatedAt = kept.graduatedAt
                new.archivedAt = kept.archivedAt
                if !kept.frozenDays.isEmpty {
                    new.freezeUsedDatesArray = kept.frozenDays.sorted().map { ContinuumDay.storageDate(for: $0) }
                }
                context.insert(new)
                return new
            }()
            habit.setCompletedKeys(habit.completedDayKeys.union(kept.days), modifiedAt: Date(timeIntervalSince1970: 0))
        }
        try? context.save()
    }

    /// The person deleted these, so they aren't missing.
    func forget(_ ids: Set<UUID>) {
        guard let vault = load() else { return }
        replace(with: vault.filter { !ids.contains($0.id) })
    }

    /// Everything was deleted for good, so no earlier copy stays either.
    func forgetAll() {
        save([])
        try? FileManager.default.removeItem(at: previousFile)
    }

    /// "I removed it": what's in the store now is right.
    func accept(_ lost: [VaultHabit]) {
        guard let vault = load() else { return }
        let gone = Dictionary(lost.map { ($0.id, $0.days) }, uniquingKeysWith: { $0.union($1) })
        replace(with: vault.map { habit in
            var habit = habit
            habit.days.subtract(gone[habit.id] ?? [])
            return habit
        })
    }

    // MARK: File

    private func replace(with habits: [VaultHabit]) {
        if let data = try? Data(contentsOf: file) { try? data.write(to: previousFile, options: .atomic) }
        save(habits)
    }

    /// Nil when there is a file but it can't be read: don't write over it.
    private func load() -> [VaultHabit]? {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode([VaultHabit].self, from: data)
    }

    private func save(_ habits: [VaultHabit]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(habits) else { return }
        try? data.write(to: file, options: .atomic)
    }

    private func snapshot(_ context: ModelContext) throws -> ([VaultHabit], [UUID: Set<Int>]) {
        let live = try context.fetch(FetchDescriptor<Habit>()).map {
            VaultHabit(id: $0.id, name: $0.name, createdAt: $0.createdAt, order: $0.order,
                       days: Set($0.completedDayKeys.map(ContinuumDay.repaired)), frozenDays: $0.frozenDayKeys,
                       reminderEnabled: $0.reminderEnabled, reminderHour: $0.reminderHour,
                       reminderMinute: $0.reminderMinute, graduatedAt: $0.graduatedAt, archivedAt: $0.archivedAt)
        }
        var removed: [UUID: Set<Int>] = [:]
        for mark in try context.fetch(FetchDescriptor<CompletionMark>(predicate: #Predicate { !$0.isCompleted })) {
            removed[mark.habitId, default: []].insert(ContinuumDay.repaired(mark.dayKey))
        }
        return (live, removed)
    }
}
