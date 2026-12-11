import Testing
import Foundation
import SwiftData
@testable import continuum

/// Seeds the simulator's store for App Store screenshots. Not a test of
/// anything: run one with -only-testing, then launch the app. Days are
/// relative to today, so the numbers come out the same whenever it runs:
/// 85% pooled, up 4 this week, 4 of 6 done today.
@MainActor
private enum ScreenshotSeed {
    /// Name, first day (days back), missed days (days back), done today.
    /// Misses thin out over time and cluster 66–72 days back, the stretch
    /// that just left the window, so the trends point up.
    static let habits: [(name: String, start: Int, missed: [Int], doneToday: Bool)] = [
        // Months of it: the deep-blue end
        ("Meditate", 200, [12, 31, 49, 67, 68, 70, 72, 81, 95, 110, 126, 150, 171], true),
        ("Read 30 Pages", 100, [9, 20, 27, 38, 46, 55, 61, 66, 67, 69, 70, 71, 72, 84, 91], true),
        // Its stats bars climb week by week, 42% to 100%; formed at 81%
        ("Lift Heavy", 120, [17, 24, 29, 33, 38, 43, 47, 50, 54, 57, 61, 64, 67, 69, 71, 74, 76, 78, 80,
                             82, 83, 86, 89, 93, 97, 100, 104, 108, 113, 117], false),
        // A month in, so half its grid is lit: green, between the two ends
        ("Journal", 38, [8, 17, 26, 33], true),
        // A week old at 85%: colour takes time as well, so it's still coral
        ("No Phone in Bed", 6, [3], true),
        // Missed yesterday only: holding it today is a clean comeback. 73%,
        // so not formed
        ("Zone 2 Cardio", 110, [1, 9, 13, 16, 18, 22, 26, 29, 33, 37, 41, 44, 48, 51, 55, 58, 62, 74, 79, 86,
                                93, 99], false),
    ]

    /// Habits that qualify (66 days in, 80% done) are marked formed, except
    /// `unformed` — which then graduates on its next hold, for the graduation shot.
    /// One habit at each step of the colour ramp, none done yet today so
    /// every card shows its full colour: week one ember to month six deep blue.
    static let colourJourney: [(name: String, start: Int, missed: [Int], doneToday: Bool)] = [
        ("Stretch", 7, [], false),
        ("Floss", 15, [13], false),
        ("Walk 8k Steps", 30, [11, 23], false),
        ("Read 30 Pages", 70, [9, 33, 52], false),
        ("Journal", 105, [16, 44, 61, 90], false),
        ("Meditate", 200, [12, 31, 49, 67, 95, 126, 150, 171], false),
    ]

    static func seed(unformed: Set<String> = [], habits: [(name: String, start: Int, missed: [Int], doneToday: Bool)] = ScreenshotSeed.habits) throws {
        let ctx = continuumApp.sharedModelContainer.mainContext
        // Cleared on purpose, so the app shouldn't offer the old ones back
        HistoryVault.shared.forgetAll()
        for habit in try ctx.fetch(FetchDescriptor<Habit>()) { ctx.delete(habit) }
        for mark in try ctx.fetch(FetchDescriptor<CompletionMark>()) { ctx.delete(mark) }

        let today = ContinuumDay.todayKey()
        for (order, spec) in habits.enumerated() {
            let habit = Habit(name: spec.name, order: order)
            habit.createdAt = ContinuumDay.storageDate(for: ContinuumDay.key(byAdding: -spec.start, to: today))
            ctx.insert(habit)
            let missed = Set(spec.missed)
            let days = (spec.doneToday ? 0 : 1)...spec.start
            habit.setCompletedKeys(Set(days.filter { !missed.contains($0) }.map {
                ContinuumDay.key(byAdding: -$0, to: today)
            }))
            if !unformed.contains(spec.name) { _ = habit.checkAndMarkGraduation() }
        }
        try ctx.save()

        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(true, forKey: "hasCompletedWalkthrough")
        // Nothing pops over the shots: no reminder offer, no review sheet
        defaults.set(true, forKey: "hasAskedForReminders")
        defaults.set(21, forKey: "reviewRequestedForMilestone")
        defaults.set(true, forKey: "hasShownCheckIn")
        defaults.set(0, forKey: "lastMinorMilestoneCelebrationKey")
        defaults.set(0, forKey: "lastPerfectDayCelebrationKey")
    }
}

/// Set by CI (`TEST_RUNNER_SKIP_SEEDS=1`). The seed deletes every habit in the
/// shared store while the host app's UI still holds them, and SwiftData
/// intermittently traps on a detached `completedDates` fault. Seeds aren't
/// tests; they only matter when run by hand for screenshots.
private let skipSeeds = ProcessInfo.processInfo.environment["SKIP_SEEDS"] != nil

@MainActor
@Test(.disabled(if: skipSeeds, "CI: wipes the live app's store mid-render and traps"))
func seedForScreenshots() throws {
    try ScreenshotSeed.seed()
}

@MainActor
@Test(.disabled(if: skipSeeds, "CI: wipes the live app's store mid-render and traps"))
func seedForColourScreenshot() throws {
    try ScreenshotSeed.seed(habits: ScreenshotSeed.colourJourney)
}

@MainActor
@Test(.disabled(if: skipSeeds, "CI: wipes the live app's store mid-render and traps"))
func seedForGraduationScreenshot() throws {
    // 53 of 65 today; holding it makes 54 of 66, 81%
    try ScreenshotSeed.seed(unformed: ["Lift Heavy"])
}
