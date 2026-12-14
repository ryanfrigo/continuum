//
//  continuumTests.swift
//  continuumTests
//
//  Real coverage for the logic users trust their streaks to:
//  day-key math, streaks, freezes, graduation, migration, and the
//  timezone-change scenarios that silently corrupt naive habit trackers.
//

import AVFAudio
import Testing
import Foundation
@testable import continuum

// MARK: - Helpers

private func calendar(_ tzId: String) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: tzId)!
    return c
}

private let utc = calendar("UTC")

/// A live Date at the given local wall-clock time in the given calendar.
private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 15, in cal: Calendar = utc) -> Date {
    var c = DateComponents()
    c.year = y; c.month = m; c.day = d; c.hour = hour
    return cal.date(from: c)!
}

// Every suite mutates the global test seam `ContinuumDay.calendar`, and
// Swift Testing runs sibling suites in parallel — so all suites are nested
// under one serialized root (`.serialized` applies recursively).
@Suite(.serialized)
struct ContinuumSerializedTests {}

// MARK: - Day key math

extension ContinuumSerializedTests {
@Suite(.serialized)
struct DayKeyTests {

    init() { ContinuumDay.calendar = utc }

    @Test func keyRoundTripsThroughStorage() {
        let key = 20260612
        let stored = ContinuumDay.storageDate(for: key)
        #expect(ContinuumDay.isCanonical(stored))
        #expect(ContinuumDay.key(forStorage: stored) == key)
    }

    @Test func keyForLiveDate() {
        #expect(ContinuumDay.key(for: date(2026, 6, 12)) == 20260612)
    }

    @Test func steppingCrossesMonthAndYearBoundaries() {
        #expect(ContinuumDay.key(byAdding: -1, to: 20260101) == 20251231)
        #expect(ContinuumDay.key(byAdding: 1, to: 20251231) == 20260101)
        #expect(ContinuumDay.key(byAdding: -1, to: 20260301) == 20260228)
        #expect(ContinuumDay.key(byAdding: -1, to: 20240301) == 20240229) // leap year
        #expect(ContinuumDay.key(byAdding: 30, to: 20260612) == 20260712)
    }

    @Test func daysBetween() {
        #expect(ContinuumDay.daysBetween(20260612, 20260613) == 1)
        #expect(ContinuumDay.daysBetween(20260613, 20260612) == -1)
        #expect(ContinuumDay.daysBetween(20251231, 20260101) == 1)
        #expect(ContinuumDay.daysBetween(20260101, 20261231) == 364)
    }

    @Test func weekdayIsTimezoneIndependent() {
        // 2026-06-12 is a Friday (weekday 6) no matter where you are
        ContinuumDay.calendar = calendar("Pacific/Honolulu")
        #expect(ContinuumDay.weekday(of: 20260612) == 6)
        ContinuumDay.calendar = calendar("Asia/Tokyo")
        #expect(ContinuumDay.weekday(of: 20260612) == 6)
        ContinuumDay.calendar = utc
    }
}
}

// MARK: - Streaks

extension ContinuumSerializedTests {
@Suite(.serialized)
struct StreakTests {

    init() { ContinuumDay.calendar = utc }

    @Test func toggleCompletionMarksAndUnmarksDay() {
        let habit = Habit(name: "Test")
        let day = date(2026, 6, 12)

        habit.toggleCompletion(for: day)
        #expect(habit.isCompleted(on: day))
        #expect(habit.completedDatesArray.count == 1)
        #expect(ContinuumDay.isCanonical(habit.completedDatesArray[0]))

        habit.toggleCompletion(for: day)
        #expect(!habit.isCompleted(on: day))
        #expect(habit.completedDatesArray.isEmpty)
    }

    @Test func consecutiveDaysFormAStreak() {
        let habit = Habit(name: "Test")
        for offset in 0..<5 {
            habit.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -offset, to: 20260612))
        }
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 5)
    }

    @Test func singleMissIsBridgedButNotCounted() {
        let habit = Habit(name: "Test")
        habit.setCompleted(true, forDayKey: 20260612)
        habit.setCompleted(true, forDayKey: 20260611)
        // grace day on 06-10
        habit.setCompleted(true, forDayKey: 20260609)
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 3)
    }

    @Test func twoMissesInARowBreakStreak() {
        let habit = Habit(name: "Test")
        for key in [20260612, 20260611, 20260608] { habit.setCompleted(true, forDayKey: key) }
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 2)
    }

    @Test func secondMissWithinAWeekCutsAtTheOlderGap() {
        let habit = Habit(name: "Test")
        // 06-01...06-12 done except 06-05 and 06-09 (four days apart)
        for day in 1...12 where day != 5 && day != 9 {
            habit.setCompleted(true, forDayKey: 20260600 + day)
        }
        // 06-09 takes the grace; 06-05 can't, so the run starts 06-06
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 6)
    }

    @Test func graceDaysAWeekApartBothBridge() {
        let habit = Habit(name: "Test")
        // 05-30...06-12 done except 06-02 and 06-09 (exactly 7 days apart)
        for offset in 0..<14 {
            let key = ContinuumDay.key(byAdding: -offset, to: 20260612)
            if key != 20260609 && key != 20260602 { habit.setCompleted(true, forDayKey: key) }
        }
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 12)
        #expect(habit.longestStreak() == 12)
    }

    @Test func unmarkedDayIsPendingGrace() {
        let habit = Habit(name: "Test")
        habit.setCompleted(true, forDayKey: 20260610)
        habit.setCompleted(true, forDayKey: 20260611)
        // 06-12 not marked yet: the streak survives if it gets done
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 2)
    }

    @Test func streakAsOfPastDate() {
        let habit = Habit(name: "Test")
        for key in [20260601, 20260602, 20260603] {
            habit.setCompleted(true, forDayKey: key)
        }
        #expect(habit.currentStreak(asOf: date(2026, 6, 3)) == 3)
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 0)
    }

    @Test func longestStreakFindsBestRun() {
        let habit = Habit(name: "Test")
        // Isolated run of 2
        for key in [20260101, 20260102] { habit.setCompleted(true, forDayKey: key) }
        // Isolated run of 5, crossing a month boundary (Feb 28 – Mar 4)
        for offset in 0..<5 { habit.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: offset, to: 20260228)) }
        #expect(habit.longestStreak() == 5)
        // Current streak is still 0 — longest is historical
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 0)
    }

    @Test func setCurrentStreakForcesExactLength() {
        let habit = Habit(name: "Test")
        // Pre-existing longer chain
        for offset in 0..<10 {
            habit.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -offset, to: 20260612))
        }
        habit.setCurrentStreak(5, asOf: date(2026, 6, 12))
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 5)

        habit.setCurrentStreak(0, asOf: date(2026, 6, 12))
        #expect(!habit.isCompleted(on: date(2026, 6, 12)))
    }

    @Test func addRecentDaysDoesNotDuplicate() {
        let habit = Habit(name: "Test")
        habit.setCompleted(true, forDayKey: 20260612)
        habit.addRecentDays(3, asOf: date(2026, 6, 12))
        #expect(habit.completedDatesArray.count == 3)
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 3)
    }

    @Test func historyFlagsEndWithToday() {
        let habit = Habit(name: "Test")
        habit.setCompleted(true, forDayKey: 20260612)
        let flags = habit.historyCompletionFlags(asOf: date(2026, 6, 12))
        #expect(flags.count == 28)
        #expect(flags.last == true)
        #expect(flags.dropLast().allSatisfy { $0 == false })
    }
}
}

// MARK: - Consistency (the number every screen shows)

extension ContinuumSerializedTests {
@Suite(.serialized)
struct ConsistencyTests {

    init() { ContinuumDay.calendar = utc }

    private let today = 20260929

    private func keys(_ backs: [Int]) -> Set<Int> {
        Set(backs.map { ContinuumDay.key(byAdding: -$0, to: today) })
    }

    @Test func nothingDoneMeansNoNumber() {
        let t = HabitMath.consistency(completed: [], todayKey: today)
        #expect(t.percent == nil)
        #expect(t.fraction == 0)
    }

    @Test func firstDayDoneIsAHundred() {
        #expect(HabitMath.consistency(completed: keys([0]), todayKey: today).percent == 100)
    }

    @Test func countsFromTheFirstDoneDayNotFromDayOneOfTheWindow() {
        // 20 of the last 20 days: the old health maths read 30%
        let t = HabitMath.consistency(completed: keys(Array(0..<20)), todayKey: today)
        #expect(t == ConsistencyTally(done: 20, counted: 20))
    }

    @Test func todayCountsOnlyOnceDone() {
        // Started 3 days ago, done 2 of them, today still open
        let t = HabitMath.consistency(completed: keys([3, 1]), todayKey: today)
        #expect(t == ConsistencyTally(done: 2, counted: 3))
        #expect(t.percent == 66)
    }

    @Test func windowIsTheFourWeekGrid() {
        // Done every day for 100 days: only the grid's 28 count
        let t = HabitMath.consistency(completed: keys(Array(0..<100)), todayKey: today)
        #expect(t == ConsistencyTally(done: 28, counted: 28))
        // Same, today open: 27 counted
        let open = HabitMath.consistency(completed: keys(Array(1..<100)), todayKey: today)
        #expect(open == ConsistencyTally(done: 27, counted: 27))
    }

    @Test func aLapseShowsInTheNumberWithinTheWeek() {
        // 60 days perfect, then six missed and today open: 21 of 27 counted
        let done = keys(Array(7..<67))
        #expect(HabitMath.consistency(completed: done, todayKey: today).percent == 77)
    }

    @Test func percentRoundsDownSoNothingImperfectReadsAHundred() {
        #expect(ConsistencyTally(done: 395, counted: 396).percent == 99)
        #expect(ConsistencyTally(done: 2, counted: 3).percent == 66)
    }

    @Test func tallyAddsForPooling() {
        let sum = ConsistencyTally(done: 1, counted: 2) + ConsistencyTally(done: 3, counted: 4)
        #expect(sum == ConsistencyTally(done: 4, counted: 6))
    }

    @Test func trendIsTheChangeInTheShownNumberOverAWeek() {
        // 20 days in: missed 4 of the first 13, then perfect for 7
        let done = keys(Array(0..<20)).subtracting(keys([17, 15, 13, 11]))
        let now = HabitMath.consistency(completed: done, todayKey: today)          // 16/20 = 80
        let then = HabitMath.consistencyWeekAgo(completed: done, todayKey: today)  // 9/13 = 69
        #expect(now.percent == 80)
        #expect(then.percent == 69)
        #expect(HabitMath.trend(now: now, weekAgo: then) == 11)
    }

    @Test func trendWaitsForSevenCountedDaysAWeekAgo() {
        let young = keys(Array(0..<13))   // a week ago it had 6 counted days
        #expect(HabitMath.trend(
            now: HabitMath.consistency(completed: young, todayKey: today),
            weekAgo: HabitMath.consistencyWeekAgo(completed: young, todayKey: today)) == nil)
        let older = keys(Array(0..<14))
        #expect(HabitMath.trend(
            now: HabitMath.consistency(completed: older, todayKey: today),
            weekAgo: HabitMath.consistencyWeekAgo(completed: older, todayKey: today)) == 0)
    }

    @Test func allTimeCountsEveryDaySinceTheFirst() {
        let t = HabitMath.allTime(completed: keys([199, 100, 0]), todayKey: today)
        #expect(t == ConsistencyTally(done: 3, counted: 200))
    }

    @Test func weeklyBlocksAreOldestFirstAndEmptyBeforeTheStart() {
        let blocks = HabitMath.weeklyBlocks(completed: keys(Array(1..<10)), todayKey: today, weeks: 3)
        #expect(blocks.count == 3)
        #expect(blocks[0] == ConsistencyTally())                        // 14–20 days back: not started
        #expect(blocks[1] == ConsistencyTally(done: 3, counted: 3))    // 7–13 back: started 9 back
        #expect(blocks[2] == ConsistencyTally(done: 6, counted: 6))    // 0–6 back, today open
    }

    @Test func comebackIsADayDoneAfterAMissOnAHabitWithARhythm() {
        // done 4, 3, 2 back · missed yesterday · done today
        #expect(HabitMath.comebackGap(completed: keys([4, 3, 2, 0]), dayKey: today) == 1)
        // three missed days
        #expect(HabitMath.comebackGap(completed: keys([6, 5, 4, 0]), dayKey: today) == 3)
        // no miss
        #expect(HabitMath.comebackGap(completed: keys([3, 2, 1, 0]), dayKey: today) == nil)
        // too little history to come back to
        #expect(HabitMath.comebackGap(completed: keys([3, 2, 0]), dayKey: today) == nil)
        // today not done
        #expect(HabitMath.comebackGap(completed: keys([4, 3, 2]), dayKey: today) == nil)
    }

    @Test func colourNeedsTimeAndConsistencyTogether() {
        // Three days in at 100%: still at the red end
        #expect(HabitMath.colorProgress(completed: keys([2, 1, 0]), todayKey: today) == 3.0 / 56)
        // A perfect first four weeks is the middle (green)
        #expect(HabitMath.colorProgress(completed: keys(Array(0..<28)), todayKey: today) == 0.5)
        // Kept up for six months, it's the top (deep blue)
        #expect(HabitMath.colorProgress(completed: keys(Array(0..<180)), todayKey: today) == 1)
        // 66 days of it sits between green and blue
        let sixtySix = HabitMath.colorProgress(completed: keys(Array(0..<66)), todayKey: today)
        #expect(sixtySix > 0.6 && sixtySix < 0.7)
        // Old but slipping: every other day lately pulls it back to half
        // of what it can reach
        let slipping = keys(Array(28..<300) + Array(stride(from: 0, to: 28, by: 2)))
        #expect(HabitMath.colorProgress(completed: slipping, todayKey: today) == 0.5)
        // Future days don't count toward kept up
        #expect(HabitMath.colorProgress(completed: keys(Array(-200..<28)), todayKey: today) == 0.5)
    }

    @Test func strongCountsTodayOnlyOnceDone() {
        // 28 days in, today still open: 22 of 27 counted is 81%
        let done = keys(Array(1...27).filter { $0 % 5 != 3 })
        #expect(HabitMath.consistency(completed: done, todayKey: today) == ConsistencyTally(done: 22, counted: 27))
        #expect(HabitMath.isStrong(completed: done, todayKey: today))
        // A day younger, and it's too soon at any percentage
        #expect(!HabitMath.isStrong(completed: keys(Array(0..<27)), todayKey: today))
    }

    @Test func strongIsAStateNotABadge() {
        // Months of every day, then a bad fortnight: 14 of 27, not strong
        let done = keys(Array(14..<120))
        #expect(!HabitMath.isStrong(completed: done, todayKey: today))
    }

    @Test func pooledColourIsTheAverageOfEachHabit() {
        let pooled = HabitMath.colorProgress([keys(Array(0..<180)), keys(Array(0..<28))], todayKey: today)
        #expect(pooled == 0.75)
        #expect(HabitMath.colorProgress([], todayKey: today) == 0)
    }
}
}

// MARK: - Streak freezes

extension ContinuumSerializedTests {
@Suite(.serialized)
struct FreezeTests {

    init() { ContinuumDay.calendar = utc }

    @Test func frozenDayPreservesAndCountsInStreak() {
        let habit = Habit(name: "Test")
        // Completed two days ago and today; frozen yesterday
        habit.setCompleted(true, forDayKey: 20260610)
        habit.setCompleted(true, forDayKey: 20260612)
        habit.freezeUsedDatesArray = [ContinuumDay.storageDate(for: 20260611)]

        // A freeze from before 3.8 still bridges the gap — streak is 3, not 1
        #expect(habit.currentStreak(asOf: date(2026, 6, 12)) == 3)
    }

    @Test func frozenDaysCountAsMissedForConsistency() {
        let habit = Habit(name: "Test")
        habit.setCompleted(true, forDayKey: 20260610)
        habit.setCompleted(true, forDayKey: 20260612)
        habit.freezeUsedDatesArray = [ContinuumDay.storageDate(for: 20260611)]
        #expect(HabitMath.consistency(completed: habit.completedDayKeys, todayKey: 20260612)
                == ConsistencyTally(done: 2, counted: 3))
    }
}
}

// MARK: - Graduation

extension ContinuumSerializedTests {
@Suite(.serialized)
struct GraduationTests {

    init() { ContinuumDay.calendar = utc }

    private func makeHabit(doneBack days: some Sequence<Int>) -> Habit {
        let habit = Habit(name: "Test")
        let todayKey = ContinuumDay.todayKey()
        for back in days {
            habit.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -back, to: todayKey))
        }
        return habit
    }

    @Test func strongAfterFourWeeksWithFourInFiveDone() {
        // 28 days, today included, every fifth one missed: 23 of 28
        let habit = makeHabit(doneBack: (0..<28).filter { $0 % 5 != 3 })
        #expect(habit.consistency.percent == 82)
        #expect(habit.checkAndMarkGraduation() == true)
        #expect(habit.isGraduated)
        // Only marks once
        #expect(habit.checkAndMarkGraduation() == false)
    }

    @Test func notStrongJustUnderEightyPercent() {
        // Two more misses: 21 of 28
        let habit = makeHabit(doneBack: (0..<28).filter { $0 % 5 != 3 && $0 != 1 && $0 != 2 })
        #expect(habit.consistency.percent == 75)
        #expect(habit.checkAndMarkGraduation() == false)
    }

    @Test func notStrongBeforeFourWeeksEvenAtAHundred() {
        let habit = makeHabit(doneBack: 0..<27)
        #expect(habit.consistency.percent == 100)
        #expect(habit.checkAndMarkGraduation() == false)
        #expect(!habit.isGraduated)
    }

    @Test func manyDaysSpreadThinIsNotStrong() {
        // 66 done, every other day across 131: 50%
        let habit = makeHabit(doneBack: (0..<66).map { $0 * 2 })
        #expect(habit.daysDone == 66)
        #expect(habit.checkAndMarkGraduation() == false)
    }
}
}

// MARK: - Timezone safety (the bugs this rewrite exists to prevent)

extension ContinuumSerializedTests {
@Suite(.serialized)
struct TimezoneTests {

    init() { ContinuumDay.calendar = utc }

    @Test func completedDaysSurviveTimezoneChange() {
        // Complete a habit while "in" Tokyo
        ContinuumDay.calendar = calendar("Asia/Tokyo")
        let habit = Habit(name: "Test")
        let tokyoEvening = date(2026, 6, 12, hour: 21, in: calendar("Asia/Tokyo"))
        habit.toggleCompletion(for: tokyoEvening)
        #expect(habit.completedDayKeys == [20260612])

        // Fly to Honolulu (21 hours behind Tokyo)
        ContinuumDay.calendar = calendar("Pacific/Honolulu")

        // The recorded day must still be June 12 — with the old midnight-local
        // storage, this exact scenario shifted history back a day.
        #expect(habit.completedDayKeys == [20260612])

        ContinuumDay.calendar = utc
    }

    @Test func streakIntactAfterWestwardTravel() {
        ContinuumDay.calendar = calendar("America/New_York")
        let habit = Habit(name: "Test")
        let ny = calendar("America/New_York")
        habit.toggleCompletion(for: date(2026, 6, 10, in: ny))
        habit.toggleCompletion(for: date(2026, 6, 11, in: ny))
        habit.toggleCompletion(for: date(2026, 6, 12, in: ny))

        ContinuumDay.calendar = calendar("Pacific/Honolulu")
        let hnl = calendar("Pacific/Honolulu")
        // Same wall-clock day in Honolulu — streak must still be 3
        #expect(habit.currentStreak(asOf: date(2026, 6, 12, in: hnl)) == 3)

        ContinuumDay.calendar = utc
    }

    @Test func legacyMidnightDatesMigrateToSameDay() {
        ContinuumDay.calendar = calendar("America/New_York")
        let ny = calendar("America/New_York")

        let habit = Habit(name: "Test")
        // Simulate v3.0 storage: midnight-local timestamps written directly
        let legacy = [
            ny.startOfDay(for: date(2026, 6, 10, in: ny)),
            ny.startOfDay(for: date(2026, 6, 11, in: ny)),
            ny.startOfDay(for: date(2026, 6, 12, in: ny)),
        ]
        habit.completedDates = legacy
        #expect(legacy.allSatisfy { !ContinuumDay.isCanonical($0) })

        // Migration (runs on launch, same timezone as the data was written in)
        let changed = habit.migrateToCanonicalStorage()
        #expect(changed)
        #expect(habit.completedDatesArray.allSatisfy { ContinuumDay.isCanonical($0) })
        #expect(habit.completedDayKeys == [20260610, 20260611, 20260612])

        // Second run is a no-op
        #expect(habit.migrateToCanonicalStorage() == false)

        ContinuumDay.calendar = utc
    }

    @Test func legacyAucklandMidnightsDoNotShiftBackADay() {
        // NZST is UTC+12: local midnight IS 12:00:00 UTC of the previous day,
        // so legacy dates from these zones collide with a naive noon-UTC
        // canonical marker. Migration must not shift this user's history.
        ContinuumDay.calendar = calendar("Pacific/Auckland")
        let akl = calendar("Pacific/Auckland")

        let habit = Habit(name: "Test")
        habit.completedDates = [
            akl.startOfDay(for: date(2026, 6, 10, in: akl)),
            akl.startOfDay(for: date(2026, 6, 11, in: akl)),
            akl.startOfDay(for: date(2026, 6, 12, in: akl)),
        ]

        // Read path must be right even before migration runs
        #expect(habit.completedDayKeys == [20260610, 20260611, 20260612])

        #expect(habit.migrateToCanonicalStorage())
        #expect(habit.completedDayKeys == [20260610, 20260611, 20260612])
        #expect(habit.completedDatesArray.allSatisfy { ContinuumDay.isCanonical($0) })
        #expect(habit.currentStreak(asOf: date(2026, 6, 12, in: akl)) == 3)

        ContinuumDay.calendar = utc
    }

    @Test func dstTransitionDoesNotBreakStreak() {
        // US DST spring-forward: March 8, 2026 (2am -> 3am, a 23-hour day)
        ContinuumDay.calendar = calendar("America/New_York")
        let ny = calendar("America/New_York")
        let habit = Habit(name: "Test")
        habit.toggleCompletion(for: date(2026, 3, 7, in: ny))
        habit.toggleCompletion(for: date(2026, 3, 8, in: ny))
        habit.toggleCompletion(for: date(2026, 3, 9, in: ny))
        #expect(habit.currentStreak(asOf: date(2026, 3, 9, in: ny)) == 3)

        ContinuumDay.calendar = utc
    }
}
}

// MARK: - Widget data parity

extension ContinuumSerializedTests {
@Suite(.serialized)
struct WidgetParityTests {

    init() { ContinuumDay.calendar = utc }

    @Test func widgetSnapshotAgreesWithApp() {
        let habit = Habit(name: "Test")
        let today = ContinuumDay.todayKey()
        for back in [20, 18, 15, 9, 8, 7, 3, 1] {
            habit.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -back, to: today))
        }
        let data = HabitData(from: habit)
        #expect(data.consistency == habit.consistency)
        #expect(data.consistency == ConsistencyTally(done: 8, counted: 20))
        #expect(data.consistencyTrend == habit.consistencyTrend)
    }

    @Test func togglingTodayProducesCanonicalDatesAndQueueState() {
        let habit = Habit(name: "Test")
        let data = HabitData(from: habit)

        let (toggled, nowCompleted) = data.togglingToday()
        #expect(nowCompleted == true)
        #expect(toggled.isCompletedToday)
        #expect(toggled.completedDates.allSatisfy { ContinuumDay.isCanonical($0) })

        let (untoggled, nowCompleted2) = toggled.togglingToday()
        #expect(nowCompleted2 == false)
        #expect(!untoggled.isCompletedToday)
        #expect(untoggled.completedDates.isEmpty)
    }
}
}

// MARK: - Perfect weeks

extension ContinuumSerializedTests {
@Suite(.serialized)
struct PerfectWeekTests {

    init() { ContinuumDay.calendar = utc }

    @Test func countsTrailingPerfectDays() {
        let a: (Set<Int>, Int) = (Set((8...12).map { 20260600 + $0 }), 20260601)
        let b: (Set<Int>, Int) = ([20260611, 20260612], 20260611)

        // Days 11–12: both active and complete. Days 8–10: only `a` existed
        // and completed. Day 7: `a` active but not complete → run ends.
        let run = HabitMath.consecutivePerfectDays(habits: [a, b], asOfKey: 20260612)
        #expect(run == 5)
    }

    @Test func missedTodayMeansZero() {
        let a: (Set<Int>, Int) = ([20260611], 20260601)
        #expect(HabitMath.consecutivePerfectDays(habits: [a], asOfKey: 20260612) == 0)
    }

    @Test func noHabitsMeansZero() {
        #expect(HabitMath.consecutivePerfectDays(habits: [], asOfKey: 20260612) == 0)
    }

    @Test func sevenStraightPerfectDaysIsOneWeek() {
        let keys = Set((0..<7).map { ContinuumDay.key(byAdding: -$0, to: 20260612) })
        let a: (Set<Int>, Int) = (keys, 20260101)
        let b: (Set<Int>, Int) = (keys, 20260101)
        let run = HabitMath.consecutivePerfectDays(habits: [a, b], asOfKey: 20260612)
        #expect(run == 7)
        #expect(run % 7 == 0)
    }
}
}

// MARK: - CloudKit duplicate merging

extension ContinuumSerializedTests {
@Suite(.serialized)
struct DedupeTests {

    init() { ContinuumDay.calendar = utc }

    @Test func absorbMergesHistoriesWithoutLosingDays() {
        let id = UUID()
        let a = Habit(id: id, name: "Run")
        a.setCompleted(true, forDayKey: 20260610)
        a.setCompleted(true, forDayKey: 20260611)
        a.streakFreezeCount = 1

        let b = Habit(id: id, name: "Run")
        b.setCompleted(true, forDayKey: 20260611)
        b.setCompleted(true, forDayKey: 20260612)
        b.streakFreezeCount = 2
        b.graduatedAt = Date()

        a.absorb(b)
        #expect(a.completedDayKeys == [20260610, 20260611, 20260612])
        #expect(a.streakFreezeCount == 2)
        #expect(a.isGraduated)
        #expect(a.currentStreak(asOf: date(2026, 6, 12)) == 3)
    }
}
}

// MARK: - Notification planning

extension ContinuumSerializedTests {
@Suite(.serialized)
struct NotificationPlannerTests {

    init() { ContinuumDay.calendar = utc }

    private let today = 20260914

    /// A habit with a reminder at `hour`:00, done on the given days back.
    private func habit(done backs: [Int], reminderHour: Int = 9) -> Habit {
        let h = Habit(name: "Read", reminderEnabled: true, reminderHour: reminderHour)
        for back in backs {
            h.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -back, to: today))
        }
        return h
    }

    private func plan(_ h: Habit, hour: Int = 7, minute: Int = 0) -> [PlannedNotification] {
        NotificationPlanner.plan(for: h, todayKey: today, hour: hour, minute: minute)
    }

    private func alerts(_ items: [PlannedNotification]) -> [PlannedNotification] {
        items.filter { $0.identifier.hasPrefix(NotificationID.missAlertPrefix) }
    }

    @Test func disabledReminderSchedulesNothingIncludingAlerts() {
        let h = habit(done: [5, 4, 3, 2])
        h.reminderEnabled = false
        #expect(plan(h).isEmpty)
    }

    @Test func morningReminderSaysWhatTodayDoesToTheNumber() {
        // 21 of 40 days, today open: 52% now, 22 of 41 = 53 if done
        let h = habit(done: Array(stride(from: 2, through: 40, by: 2)) + [1])
        let body = plan(h).first { $0.identifier == NotificationID.reminder(habitId: h.id, dayKey: today) }?.body
        #expect(body?.contains("53") == true)
        #expect(body?.contains("Day one") == false)
    }

    @Test func completedTodaySilencesToday() {
        #expect(!plan(habit(done: [2, 1, 0])).contains { $0.dayKey == today })
    }

    @Test func dayAfterAMissGetsTheNeverMissTwiceAlert() {
        let items = alerts(plan(habit(done: [5, 4, 3, 2])))
        #expect(items.map(\.dayKey) == [today])
        #expect(items.first?.hour == 20)
        #expect(items.first?.title == "Read: never miss twice")
    }

    @Test func twoMissesInARowGetNoAlert() {
        #expect(alerts(plan(habit(done: [5, 4, 3]))).isEmpty)
    }

    @Test func openTodayArmsTomorrowsAlert() {
        let tomorrow = ContinuumDay.key(byAdding: 1, to: today)
        #expect(alerts(plan(habit(done: [3, 2, 1]))).map(\.dayKey) == [tomorrow])
    }

    @Test func doneTodayArmsTheDayAfterTomorrowInstead() {
        // Tomorrow is the only day that can still go missing before it; if the
        // app isn't opened again, this is the alert that catches the miss
        let dayAfter = ContinuumDay.key(byAdding: 2, to: today)
        #expect(alerts(plan(habit(done: [3, 2, 1, 0]))).map(\.dayKey) == [dayAfter])
    }

    @Test func eveningReminderReplacesTheAlert() {
        let items = plan(habit(done: [5, 4, 3, 2], reminderHour: 21))
        #expect(alerts(items).isEmpty)
        #expect(items.contains { $0.dayKey == today && $0.hour == 21 })
        // An hour before the alert is still one evening, two pings
        #expect(alerts(plan(habit(done: [5, 4, 3, 2], reminderHour: 19))).isEmpty)
        #expect(!alerts(plan(habit(done: [5, 4, 3, 2], reminderHour: 16))).isEmpty)
    }

    @Test func pastEightNoAlertTonight() {
        #expect(alerts(plan(habit(done: [5, 4, 3, 2]), hour: 20, minute: 30)).isEmpty)
    }

    @Test func daysNotYetKnownGetNeutralText() {
        // Today open: tomorrow's number depends on today
        let later = plan(habit(done: [3, 2, 1])).filter {
            $0.dayKey != today && $0.identifier.hasPrefix(NotificationID.reminderPrefix)
        }
        #expect(later.count == 2)
        #expect(later.allSatisfy { !$0.body.contains("%") })
    }

    @Test func pastTimesTodayAreSkipped() {
        #expect(!plan(habit(done: [3, 2, 1]), hour: 20, minute: 30).contains { $0.dayKey == today })
    }

    @Test func reminderAtTheExactCurrentMinuteIsSkipped() {
        let h = habit(done: [])
        #expect(!plan(h, hour: 9, minute: 0).contains { $0.dayKey == today })
        #expect(plan(h, hour: 8, minute: 59).contains { $0.dayKey == today })
    }

    @Test func horizonCrossesMonthBoundaryWithDateKeyedIds() {
        let h = Habit(name: "Read", reminderEnabled: true)
        let keys = NotificationPlanner.plan(for: h, todayKey: 20260930, hour: 7, minute: 0).map(\.dayKey)
        #expect(keys == [20260930, 20261001, 20261002])
    }

    @Test func remindersOnlyOnChosenDays() {
        // Wed 30 Sep, Thu 1 Oct, Fri 2 Oct; reminders on Wednesday and Friday
        let h = Habit(name: "Cardio", reminderEnabled: true)
        let items = NotificationPlanner.plan(for: h, todayKey: 20260930, hour: 7, minute: 0, days: [4, 6])
        #expect(items.map(\.dayKey) == [20260930, 20261002])
        // A day off sends nothing, the never-miss-twice alert included
        let missed = Habit(name: "Cardio", reminderEnabled: true)
        missed.setCompleted(true, forDayKey: 20260928)
        let offToday = NotificationPlanner.plan(for: missed, todayKey: 20260930, hour: 7, minute: 0, days: [5, 6])
        #expect(!offToday.contains { $0.dayKey == 20260930 })
    }

    @Test func reminderDaysRoundTrip() {
        let defaults = UserDefaults(suiteName: "reminderDaysTest")!
        defer { defaults.removePersistentDomain(forName: "reminderDaysTest") }
        let id = UUID()
        #expect(ReminderDays.days(for: id, in: defaults) == ReminderDays.everyDay)
        ReminderDays.set([2, 4, 6], for: id, in: defaults)
        #expect(ReminderDays.days(for: id, in: defaults) == [2, 4, 6])
        // Every day, or none, is stored as nothing
        ReminderDays.set([], for: id, in: defaults)
        #expect(ReminderDays.days(for: id, in: defaults) == ReminderDays.everyDay)
    }

    @Test func manyHabitsCapAtSystemLimitKeepingSoonest() {
        let habits = (0..<20).map { _ in habit(done: [5, 4, 3, 2]) }
        let items = NotificationPlanner.plan(for: habits, todayKey: today, hour: 7, minute: 0)
        #expect(items.count == NotificationPlanner.systemPendingLimit)
        #expect(items.map(\.fireOrder) == items.map(\.fireOrder).sorted())
        // Every habit keeps today's reminder and today's alert
        #expect(items.filter { $0.dayKey == today }.count == 40)
    }

    @Test func legacyAndCurrentIdsAreOwned() {
        let id = UUID()
        #expect(NotificationID.isOwned("habit-reminder-\(id.uuidString)-day3"))
        #expect(NotificationID.isOwned("streak-risk-\(id.uuidString)-next"))
        #expect(NotificationID.isOwned(NotificationID.reminder(habitId: id, dayKey: today)))
        #expect(NotificationID.isOwned(NotificationID.missAlert(habitId: id, dayKey: today)))
        #expect(!NotificationID.isOwned("something-else"))
    }
}
}

// MARK: - Per-day completion ledger (cross-device merge)

import SwiftData

extension ContinuumSerializedTests {
@Suite(.serialized)
struct CompletionLedgerTests {

    init() { ContinuumDay.calendar = utc }

    private func mark(_ day: Int, _ done: Bool, at seconds: TimeInterval, id: UUID = UUID()) -> MarkSnapshot {
        MarkSnapshot(markId: id, dayKey: day, isCompleted: done, modifiedAt: Date(timeIntervalSince1970: seconds))
    }

    @Test func editsToDifferentDaysOnTwoDevicesBothSurvive() {
        // Phone marked Monday, iPad marked Tuesday; the iPad's array won the
        // last-writer-wins race and only has Tuesday.
        let result = CompletionLedger.merge(
            arrayKeys: [20260915],
            marks: [mark(20260914, true, at: 100), mark(20260915, true, at: 200)]
        )
        #expect(result.completed == [20260914, 20260915])
    }

    @Test func unCompletionBeatsStaleArrayCopy() {
        let result = CompletionLedger.merge(
            arrayKeys: [20260914],
            marks: [mark(20260914, true, at: 100), mark(20260914, false, at: 200)]
        )
        #expect(result.completed.isEmpty)
        #expect(result.duplicateMarkIds.count == 1)
    }

    @Test func unmarkedDaysFollowTheArraySoA33DeviceCanStillUncomplete() {
        // Old history lives only in the array; a 3.3 device then un-completes 09-02
        let before = CompletionLedger.merge(arrayKeys: [20260901, 20260902], marks: [])
        #expect(before.completed == [20260901, 20260902])
        let after = CompletionLedger.merge(arrayKeys: [20260901], marks: [])
        #expect(after.completed == [20260901])
    }

    @Test func tiesKeepCompletionAndPickSameSurvivorOnEveryDevice() {
        let a = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let forward = CompletionLedger.merge(arrayKeys: [], marks: [mark(20260914, true, at: 5, id: b), mark(20260914, true, at: 5, id: a)])
        let reverse = CompletionLedger.merge(arrayKeys: [], marks: [mark(20260914, true, at: 5, id: a), mark(20260914, true, at: 5, id: b)])
        #expect(forward.duplicateMarkIds == [b])
        #expect(reverse.duplicateMarkIds == [b])

        let conflict = CompletionLedger.merge(arrayKeys: [], marks: [mark(20260914, false, at: 5), mark(20260914, true, at: 5)])
        #expect(conflict.completed == [20260914])
    }

    @MainActor
    @Test func twoDevicesConvergeThroughTheLedger() throws {
        let container = try ModelContainer(
            for: Habit.self, CompletionMark.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let habit = Habit(name: "Run")
        context.insert(habit)

        // Pre-3.4 history lives in the array; reconcile leaves it alone
        habit.completedDatesArray = [ContinuumDay.storageDate(for: 20260910)]
        #expect(!CompletionLedger.reconcile(habits: [habit], in: context))

        // Local edits record marks; toggling twice updates one mark in place
        habit.setCompleted(true, forDayKey: 20260914)
        habit.setCompleted(false, forDayKey: 20260914)
        habit.setCompleted(true, forDayKey: 20260914)
        let marks = try context.fetch(FetchDescriptor<CompletionMark>())
        #expect(marks.filter { $0.dayKey == 20260914 }.count == 1)

        // Another device's Tuesday mark arrives, then its array (which has the
        // old history and Tuesday, but not our Monday) wins last-writer-wins
        context.insert(CompletionMark(habitId: habit.id, dayKey: 20260915, isCompleted: true))
        habit.completedDatesArray = [20260910, 20260915].map { ContinuumDay.storageDate(for: $0) }

        #expect(CompletionLedger.reconcile(habits: [habit], in: context))
        #expect(habit.completedDayKeys == [20260910, 20260914, 20260915])
        #expect(!CompletionLedger.reconcile(habits: [habit], in: context))  // idempotent

        // Un-completing on this device beats a stale array that still has the day
        habit.setCompleted(false, forDayKey: 20260915)
        habit.completedDatesArray = [20260910, 20260914, 20260915].map { ContinuumDay.storageDate(for: $0) }
        CompletionLedger.reconcile(habits: [habit], in: context)
        #expect(habit.completedDayKeys == [20260910, 20260914])
    }
}
}

// MARK: - Milestone detection

extension ContinuumSerializedTests {
@Suite(.serialized)
struct MilestoneDetectorTests {

    init() { ContinuumDay.calendar = utc }

    private let today = 20260929

    private func keys(_ backs: [Int]) -> Set<Int> {
        Set(backs.map { ContinuumDay.key(byAdding: -$0, to: today) })
    }

    /// Events for marking `mark` days back on top of `history`.
    private func events(_ history: [Int], mark: Int = 0, graduated: Bool = false,
                        smallShown: Bool = false, celebrated: Int = 0) -> [CelebrationEvent] {
        let before = keys(history)
        let marked = ContinuumDay.key(byAdding: -mark, to: today)
        return MilestoneDetector.events(
            before: before, after: before.union([marked]), markedKey: marked, todayKey: today,
            isAlreadyGraduated: graduated, smallMomentShownToday: smallShown, highestLevelCelebrated: celebrated
        )
    }

    private func isMilestone(_ e: CelebrationEvent) -> Bool { if case .milestone = e { return true }; return false }
    private func isLevel(_ e: CelebrationEvent) -> Bool { if case .level = e { return true }; return false }
    private func isComeback(_ e: CelebrationEvent) -> Bool { if case .comeback = e { return true }; return false }

    @Test func daysDoneMilestonesCountAnyOrder() {
        // 6 days scattered over two weeks, the 7th today
        #expect(events([12, 10, 8, 6, 4, 2]).contains(.milestone(.seven)))
        #expect(!events([12, 10, 8, 6, 4, 2, 1]).contains(where: isMilestone))
    }

    @Test func strongMomentNeedsFourWeeksMostlyDone() {
        // Every other day for months: 50%, not strong
        let every2nd = (1...65).map { $0 * 2 }
        #expect(!events(every2nd).contains(.graduation))
        // 28 days in, 23 of them done: strong on this mark
        let mostly = Array(1...27).filter { $0 % 5 != 3 }
        #expect(events(mostly) == [.graduation])
        #expect(!events(mostly, graduated: true).contains(.graduation))
    }

    @Test func alreadyQualifiedGraduatesOnTheNextCompletion() {
        // 80 days all done before this rule arrived: strong on the next mark
        #expect(events(Array(1...80)) == [.graduation])
    }

    @Test func minorMilestonesAndComebacksShareOneSlotADay() {
        #expect(events([2, 1]) == [.milestone(.three)])
        #expect(events([2, 1], smallShown: true).isEmpty)
        // A major one still fires after a small moment today
        #expect(events([12, 10, 8, 6, 4, 2], smallShown: true) == [.milestone(.seven)])
        #expect(!events([6, 5, 4, 3, 2], smallShown: true).contains(where: isComeback))
    }

    @Test func levelNeedsFourteenCountedDays() {
        // 15 of 16 counted (93%)
        #expect(events(Array(1...15).filter { $0 != 8 }) == [.level(90)])
        // 3 of 4 → 4 of 5 moves the number, but 5 days is too young to mean it
        #expect(!events([4, 3, 1]).contains(where: isLevel))
    }

    @Test func aLevelFiresOnceNotEachTimeTheDenominatorWobbles() {
        // Every other day for months: 13/27 (48%) becomes 14/28 (50%) on every done day
        let alternating = (1...60).map { $0 * 2 }
        #expect(events(alternating) == [.level(50)])
        #expect(!events(alternating, celebrated: 50).contains(where: isLevel))
    }

    @Test func aHundredIsReachable() {
        // Every day done: the number is 100 before and after today's mark, so a
        // rule looking for a crossing never fired it
        #expect(events(Array(1...22), celebrated: 90) == [.level(100)])
    }

    @Test func comebackAfterOneMiss() {
        #expect(events([6, 5, 4, 3, 2]) == [.comeback(gap: 1)])
    }

    @Test func comebackAtMostOnceAWeekPerHabit() {
        // Came back 3 days ago (done 7,6,5 · missed 4 · done 3), so not again today
        #expect(!events([7, 6, 5, 3, 2]).contains(where: isComeback))
    }

    @Test func backfillingYesterdayIsNotAComeback() {
        #expect(!events([5, 4, 3], mark: 1).contains(where: isComeback))
    }

    private func tile(_ event: CelebrationEvent, _ days: [Int]) -> TileCelebration? {
        TileCelebration(event, completed: keys(days), todayKey: today)
    }

    @Test func tileCopy() {
        let week = Array(0..<7)
        #expect(tile(.graduation, week) == nil)
        #expect(tile(.milestone(.seven), week)?.value == "7")
        #expect(tile(.milestone(.seven), week)?.isShareable == true)
        #expect(tile(.milestone(.one), [0])?.isShareable == false)
        #expect(tile(.milestone(.one), [0])?.caption == "first mark")
        #expect(tile(.comeback(gap: 1), [0, 2])?.caption == "didn't miss twice")
        #expect(tile(.comeback(gap: 4), [0, 5])?.caption == "picked it back up")
    }

    @Test func daysDoneCopyOnlyClaimsARunWhenThereWasOne() {
        // Seven in a row
        #expect(tile(.milestone(.seven), Array(0..<7))?.caption == "every day so far")
        // Seven scattered over 19 days: a count, not a week
        #expect(tile(.milestone(.seven), [18, 15, 12, 9, 6, 3, 0])?.caption == "in 19 days")
        #expect(tile(.milestone(.hundred), Array(0..<100) + [139])?.caption == "in 140 days")
    }

    @Test func levelTileShowsTheRealNumber() {
        // 14 of 15 days: 93%, which reached the 90 level
        let days = Array(0..<15).filter { $0 != 7 }
        #expect(tile(.level(90), days)?.value == "93%")
        #expect(tile(.level(90), days)?.caption == "nine days in ten")
        // Every other day: 14 of 27, shown as 51%, not the 50 it reached
        #expect(tile(.level(50), Array(stride(from: 0, to: 28, by: 2)))?.value == "51%")
        #expect(tile(.level(100), Array(0..<20))?.caption == "every single day")
    }
}
}

// MARK: - Displayed streak (the "reads 0 until today is marked" trap)

extension ContinuumSerializedTests {
@Suite(.serialized)
struct DisplayStreakTests {

    init() { ContinuumDay.calendar = utc }

    @Test func liveStreakStaysVisibleBeforeTodayIsMarked() {
        let habit = Habit(name: "Run")
        let today = ContinuumDay.todayKey()
        for back in 1...9 {
            habit.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -back, to: today))
        }
        #expect(habit.currentStreak() == 9)     // unmarked today is a pending grace day
        #expect(habit.displayStreak == 9)       // what every screen should show

        habit.setCompleted(true, forDayKey: today)
        #expect(habit.displayStreak == 10)
    }

    @Test func brokenStreakStillReadsZero() {
        let habit = Habit(name: "Run")
        let today = ContinuumDay.todayKey()
        // Last completed three days ago: the chain is genuinely gone
        habit.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -3, to: today))
        #expect(habit.displayStreak == 0)
    }
}
}

// MARK: - Reminder opt-in prompt

extension ContinuumSerializedTests {
@Suite(.serialized)
struct ReminderPromptTests {

    @Test func asksOnceAfterTheFirstCompletion() {
        #expect(ReminderPrompt.shouldAsk(alreadyAsked: false, permission: .notDetermined,
                                         anyReminderEnabled: false, totalCompletions: 1))
        // Not before anything has been completed, not on later completions
        #expect(!ReminderPrompt.shouldAsk(alreadyAsked: false, permission: .notDetermined,
                                          anyReminderEnabled: false, totalCompletions: 0))
        #expect(!ReminderPrompt.shouldAsk(alreadyAsked: false, permission: .notDetermined,
                                          anyReminderEnabled: false, totalCompletions: 2))
    }

    @Test func neverAsksTwiceOrAfterIosHasDecided() {
        #expect(!ReminderPrompt.shouldAsk(alreadyAsked: true, permission: .notDetermined,
                                          anyReminderEnabled: false, totalCompletions: 1))
        #expect(!ReminderPrompt.shouldAsk(alreadyAsked: false, permission: .denied,
                                          anyReminderEnabled: false, totalCompletions: 1))
        #expect(!ReminderPrompt.shouldAsk(alreadyAsked: false, permission: .authorized,
                                          anyReminderEnabled: false, totalCompletions: 1))
    }

    @Test func staysQuietIfRemindersAreAlreadySetUp() {
        #expect(!ReminderPrompt.shouldAsk(alreadyAsked: false, permission: .notDetermined,
                                          anyReminderEnabled: true, totalCompletions: 1))
    }

    @Test func defaultTimeAvoidsTheEveningAlert() {
        #expect(ReminderPrompt.defaultHour < NotificationPlanner.missAlertHour)
    }
}
}

// MARK: - Reminder copy vs. an empty grid

extension ContinuumSerializedTests {
@Suite(.serialized)
struct ReminderCopyTests {

    init() { ContinuumDay.calendar = utc }

    private let today = 20260921

    private func body(_ habit: Habit) -> String {
        NotificationPlanner.plan(for: habit, todayKey: today, hour: 7, minute: 0)
            .first { $0.identifier.hasPrefix(NotificationID.reminderPrefix) }?.body ?? ""
    }

    private func habit(completing offsets: [Int]) -> Habit {
        let h = Habit(name: "Read", reminderEnabled: true)
        for back in offsets {
            h.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -back, to: today))
        }
        return h
    }

    @Test func emptyGridGetsDayOneCopy() {
        let text = body(habit(completing: []))
        #expect(["One hold fills the first square.", "The grid wants its first mark.",
                 "Every grid fills one square at a time."].contains(text))
    }

    @Test func missedYesterdayIsNotToldItNeverStarted() {
        // 40 days on the grid, missed yesterday
        let text = body(habit(completing: Array(2...41)))
        #expect(!text.contains("Day one"))
        #expect(!text.contains("first mark"))
        #expect(!text.contains("first square"))
        #expect(!text.contains("one square at a time"))
    }

    @Test func historyOlderThanTheGridCountsAsEmpty() {
        // Nothing on the four-week grid reads as a fresh start
        let text = body(habit(completing: [80, 81, 82]))
        #expect(["One hold fills the first square.", "The grid wants its first mark.",
                 "Every grid fills one square at a time."].contains(text))
    }

    @Test func aSingleDotOnTheGridIsStillHistory() {
        let text = body(habit(completing: [20]))
        #expect(!text.contains("first mark"))
    }
}
}

// MARK: - Two simulated devices sharing one ledger
//
// Stands in for the on-device test nobody wants to run: two stores, records
// shuttled between them by hand, including out-of-order delivery. It cannot
// catch CloudKit-specific failures (a wrong field type in the production
// schema, entitlements, push) — only the merge logic.

extension ContinuumSerializedTests {
@Suite(.serialized)
struct TwoDeviceSyncTests {

    init() { ContinuumDay.calendar = utc }

    private func store() throws -> ModelContext {
        ModelContext(try ModelContainer(
            for: Habit.self, CompletionMark.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        ))
    }

    /// Copy habits and marks from one store to another, the way CloudKit would:
    /// the habit's completedDates is a whole-array attribute (last writer wins),
    /// marks are independent records.
    private func deliver(from a: ModelContext, to b: ModelContext, arrayOnly: Bool = false) throws {
        let habits = try a.fetch(FetchDescriptor<Habit>())
        let existing = try b.fetch(FetchDescriptor<Habit>())
        for h in habits {
            if let there = existing.first(where: { $0.id == h.id }) {
                there.completedDatesArray = h.completedDatesArray
            } else {
                let copy = Habit(id: h.id, name: h.name)
                copy.completedDatesArray = h.completedDatesArray
                b.insert(copy)
            }
        }
        if !arrayOnly {
            let marks = try a.fetch(FetchDescriptor<CompletionMark>())
            let here = try b.fetch(FetchDescriptor<CompletionMark>())
            for m in marks where !here.contains(where: { $0.markId == m.markId }) {
                let copy = CompletionMark(habitId: m.habitId, dayKey: m.dayKey,
                                          isCompleted: m.isCompleted, modifiedAt: m.modifiedAt)
                copy.markId = m.markId
                b.insert(copy)
            }
        }
        try b.save()
    }

    private func keys(_ ctx: ModelContext) throws -> Set<Int> {
        try ctx.fetch(FetchDescriptor<Habit>()).first?.completedDayKeys ?? []
    }

    private func settle(_ ctx: ModelContext) throws {
        CompletionLedger.reconcile(habits: try ctx.fetch(FetchDescriptor<Habit>()), in: ctx)
    }

    @MainActor
    @Test func mondayOnOneDeviceAndTuesdayOnTheOtherBothSurvive() throws {
        let phone = try store(), pad = try store()
        let id = UUID()
        for ctx in [phone, pad] {
            let h = Habit(id: id, name: "Run")
            ctx.insert(h)
            h.setCompleted(true, forDayKey: 20260901)
            try ctx.save()
        }
        // Offline edits to different days — the case last-writer-wins used to lose
        try phone.fetch(FetchDescriptor<Habit>()).first!.setCompleted(true, forDayKey: 20260914)
        try pad.fetch(FetchDescriptor<Habit>()).first!.setCompleted(true, forDayKey: 20260915)
        try phone.save(); try pad.save()

        try deliver(from: phone, to: pad)
        try deliver(from: pad, to: phone)
        try settle(phone); try settle(pad)
        #expect(try keys(phone) == [20260901, 20260914, 20260915])
        #expect(try keys(pad) == [20260901, 20260914, 20260915])
    }

    @MainActor
    @Test func anArrayArrivingBeforeItsMarksStillConverges() throws {
        let phone = try store(), pad = try store()
        let id = UUID()
        for ctx in [phone, pad] {
            let h = Habit(id: id, name: "Run"); ctx.insert(h)
            h.setCompleted(true, forDayKey: 20260910); try ctx.save()
        }
        try phone.fetch(FetchDescriptor<Habit>()).first!.setCompleted(true, forDayKey: 20260914)
        try phone.save()
        try deliver(from: phone, to: pad, arrayOnly: true)   // record first, marks later
        try settle(pad)
        try deliver(from: phone, to: pad)
        try settle(pad)
        #expect(try keys(pad) == [20260910, 20260914])
    }

    @MainActor
    @Test func anUncompletionPropagatesInsteadOfComingBack() throws {
        let phone = try store(), pad = try store()
        let id = UUID()
        for ctx in [phone, pad] {
            let h = Habit(id: id, name: "Run"); ctx.insert(h)
            h.setCompleted(true, forDayKey: 20260914); try ctx.save()
        }
        try phone.fetch(FetchDescriptor<Habit>()).first!.setCompleted(false, forDayKey: 20260914)
        try phone.save()
        try deliver(from: phone, to: pad)
        try settle(pad)
        #expect(try keys(pad).isEmpty)

        try deliver(from: pad, to: phone)   // and it must not come back
        try settle(phone)
        #expect(try keys(phone).isEmpty)
    }
}
}

// MARK: - When the rating prompt is offered

extension ContinuumSerializedTests {
@Suite(.serialized)
struct ReviewPromptTests {

    /// Mirrors ContentView's rule so the milestone ladder is pinned by a test.
    private func asked(daysDone: Int, alreadyAskedAt: Int) -> Int? {
        for milestone in [7, 21] where daysDone >= milestone && alreadyAskedAt < milestone {
            return milestone
        }
        return nil
    }

    @Test func asksAtSevenDaysNotOnlyAtTwentyOne() {
        #expect(asked(daysDone: 7, alreadyAskedAt: 0) == 7)
        #expect(asked(daysDone: 6, alreadyAskedAt: 0) == nil)
    }

    @Test func asksAgainAtTwentyOneButNeverTwiceForTheSameMilestone() {
        #expect(asked(daysDone: 21, alreadyAskedAt: 7) == 21)
        #expect(asked(daysDone: 30, alreadyAskedAt: 21) == nil)
        #expect(asked(daysDone: 9, alreadyAskedAt: 7) == nil)
    }
}
}

// MARK: - Usage planner

struct UsagePlannerTests {
    private let fresh = UsagePlanner.State(onboarded: false, hasHabit: false, hasCompletion: false)
    private let setUp = UsagePlanner.State(onboarded: true, hasHabit: true, hasCompletion: true)

    @Test func newInstallOpensWithFirstOpen() {
        #expect(UsagePlanner.opening(fresh) == .firstOpen)
        #expect(UsagePlanner.opening(setUp) == .upgrade)
    }

    @Test func freshInstallOwesOpeningAndActive() {
        let due = UsagePlanner.due(opening: .firstOpen, sent: [], lastActiveDay: 0, today: 20261011, state: fresh)
        #expect(due == [.firstOpen, .active])
    }

    @Test func milestonesGoOnceActiveGoesDaily() {
        let sent: Set<UsageEvent> = [.firstOpen, .onboarded, .firstHabit, .firstCompletion]
        #expect(UsagePlanner.due(opening: .firstOpen, sent: sent, lastActiveDay: 20261011, today: 20261011, state: setUp).isEmpty)
        #expect(UsagePlanner.due(opening: .firstOpen, sent: sent, lastActiveDay: 20261011, today: 20261012, state: setUp) == [.active])
    }

    @Test func milestonesWaitForTheirState() {
        let state = UsagePlanner.State(onboarded: true, hasHabit: true, hasCompletion: false)
        let due = UsagePlanner.due(opening: .firstOpen, sent: [.firstOpen], lastActiveDay: 20261011, today: 20261011, state: state)
        #expect(due == [.onboarded, .firstHabit])
    }

    @Test func dayStringIsISO() {
        #expect(UsagePlanner.dayString(20260105) == "2026-01-05")
    }
}

struct EveningActivityPlanTests {
    private let today = 20261110

    private func keys(_ backs: [Int]) -> Set<Int> {
        Set(backs.map { ContinuumDay.key(byAdding: -$0, to: today) })
    }

    @Test func listsOnlyOpenHabitsWithWhatTodayDoes() {
        let plan = EveningActivityPlan.rows([
            ("Read", keys([0, 1, 2])),          // done today: left out
            ("Cardio", keys([1, 3])),           // 2 of 3 so far; today open isn't counted yet
            ("New", []),                        // no number yet
        ], todayKey: today)
        #expect(plan.open == 2)
        #expect(plan.rows.map(\.name) == ["Cardio", "New"])
        #expect(plan.rows[0].percent == 66 && plan.rows[0].ifDone == 75)
        #expect(plan.rows[1].percent == nil)
    }

    @Test func showsThreeNamesAndCountsTheRest() {
        let plan = EveningActivityPlan.rows((0..<5).map { ("H\($0)", Set<Int>()) }, todayKey: today)
        #expect(plan.rows.count == EveningActivityPlan.maxRows && plan.open == 5)
    }

    @Test func startsAtNineOrNowAndGoesStaleAtMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 9))!
        let late = calendar.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 22, minute: 30))!
        #expect(calendar.component(.hour, from: EveningActivityPlan.start(now: morning, calendar: calendar)) == 21)
        #expect(EveningActivityPlan.start(now: late, calendar: calendar) == late)
        #expect(EveningActivityPlan.midnight(after: late, calendar: calendar)
                == calendar.date(from: DateComponents(year: 2026, month: 11, day: 11))!)
    }
}

// MARK: - Sort, archive, pooled history (3.9)

extension ContinuumSerializedTests {
@Suite(.serialized)
@MainActor
struct HomeScreenTests {

    init() { ContinuumDay.calendar = utc }

    private func habit(_ name: String, order: Int, doneBack: [Int]) -> Habit {
        let h = Habit(name: name, order: order)
        let today = ContinuumDay.todayKey()
        for back in doneBack { h.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -back, to: today)) }
        return h
    }

    @Test func sortFollowsConsistencyAndKeepsNewHabitsLast() {
        let low = habit("low", order: 0, doneBack: [9, 3])                 // 2 of 9
        let fresh = habit("fresh", order: 1, doneBack: [])                 // no number yet
        let high = habit("high", order: 2, doneBack: Array(0..<10))        // 10 of 10
        let tieA = habit("tieA", order: 3, doneBack: [9, 3])
        let all = [high, tieA, fresh, low]
        #expect(HabitSort.manual.sorted(all).map(\.name) == ["low", "fresh", "high", "tieA"])
        #expect(HabitSort.mostConsistent.sorted(all).map(\.name) == ["high", "low", "tieA", "fresh"])
        #expect(HabitSort.leastConsistent.sorted(all).map(\.name) == ["low", "tieA", "high", "fresh"])
    }

    @Test func frozenOrderSurvivesACompletionThatWouldReSort() {
        let a = habit("a", order: 0, doneBack: Array(1...10).filter { $0 != 5 })   // 9 of 10, today open: 90%
        let b = habit("b", order: 1, doneBack: Array(0..<9).filter { $0 != 4 })      // 8 of 9: 88%
        let frozen = HabitSort.mostConsistent.sorted([a, b]).map(\.id)
        #expect(frozen == [a.id, b.id])
        // b closes the gap and would now sort first; the frozen order holds
        b.setCompleted(true, forDayKey: ContinuumDay.key(byAdding: -4, to: ContinuumDay.todayKey()))
        #expect(HabitSort.mostConsistent.sorted([a, b]).map(\.name) == ["b", "a"])
        #expect(HabitSort.mostConsistent.sorted([a, b], keeping: frozen).map(\.name) == ["a", "b"])
        // A habit added since goes after the frozen ones
        let c = habit("c", order: 2, doneBack: Array(0..<20))
        #expect(HabitSort.mostConsistent.sorted([c, b, a], keeping: frozen).map(\.name) == ["a", "b", "c"])
    }

    @Test func usageSnapshotIsNumbersOnly() {
        let today = 20260929
        let k = { (back: Int) in ContinuumDay.key(byAdding: -back, to: today) }
        let strong = Set((0..<28).map(k))                       // 28 of 28
        let patchy = Set([1, 3, 5].map(k))                      // 3 of 5, today open
        let fresh: Set<Int> = []
        let snap = UsageSnapshot.make(active: [patchy, fresh, strong], archived: 2, reminders: 1,
                                      sort: "manual", todayKey: today)
        #expect(snap.habits == 3)
        #expect(snap.archived == 2)
        #expect(snap.strong == 1)
        #expect(snap.percents == [100, 60, -1])                 // sorted, no order to match habits to
        #expect(snap.doneYesterday == 2)
        #expect(snap.overall == 31 * 100 / 33)
        #expect(snap.payload["percents"] == "100,60,-1")
        #expect(snap.payload["overall"] == "93")
        #expect(Set(snap.payload.keys) == ["habits", "archived", "strong", "overall", "percents",
                                           "done_yesterday", "reminders", "sort"])
    }

    @Test func archivedHabitsGetNoReminders() {
        let h = habit("read", order: 0, doneBack: [1])
        h.reminderEnabled = true
        #expect(!NotificationPlanner.plan(for: h, todayKey: ContinuumDay.todayKey(), hour: 7, minute: 0).isEmpty)
        h.archivedAt = Date()
        #expect(NotificationPlanner.plan(for: h, todayKey: ContinuumDay.todayKey(), hour: 7, minute: 0).isEmpty)
    }

    @Test func pooledHistoryIsTheHeaderNumberDayByDay() {
        let today = 20260929
        let a: Set<Int> = [ContinuumDay.key(byAdding: -2, to: today), ContinuumDay.key(byAdding: -1, to: today)]
        let b: Set<Int> = [ContinuumDay.key(byAdding: -1, to: today)]
        let history = HabitMath.pooledHistory([a, b], todayKey: today, days: 4)
        #expect(history.map(\.dayKey) == (0..<4).reversed().map { ContinuumDay.key(byAdding: -$0, to: today) })
        #expect(history[0].tally == ConsistencyTally())                       // before anything started
        #expect(history[1].tally == ConsistencyTally(done: 1, counted: 1))    // a's first day
        #expect(history[2].tally == ConsistencyTally(done: 3, counted: 3))
        #expect(history[3].tally == ConsistencyTally(done: 3, counted: 3))    // today open: not counted yet
    }

    @Test func doneHabitFallsInItsColumnThenMovesAcross() {
        let ids = (0..<6).map { _ in UUID() }
        var done: Set<UUID> = []
        var grid = HabitColumns(ordered: ids, isDone: { done.contains($0) })
        #expect(grid.rows == ids)

        // Top-left done: it falls to the bottom of the left column, the
        // left column rises, the right column doesn't move
        done.insert(ids[0])
        grid.fall(ids[0], isDone: { done.contains($0) })
        #expect(grid.columns[0] == [ids[2], ids[4], ids[0]])
        #expect(grid.columns[1] == [ids[1], ids[3], ids[5]])
        #expect(grid.imbalance(isDone: { done.contains($0) }) == nil)   // a part-done bottom row is fine

        // Second done in the same column: it lands on the pile, above the
        // right column's open bottom card, so it moves across
        done.insert(ids[2])
        grid.fall(ids[2], isDone: { done.contains($0) })
        #expect(grid.columns[0] == [ids[4], ids[2], ids[0]])
        #expect(grid.rebalanceStep(isDone: { done.contains($0) }) == ids[2])
        #expect(grid.columns[0] == [ids[4], ids[3], ids[0]])
        #expect(grid.columns[1] == [ids[1], ids[5], ids[2]])
        #expect(grid.rebalanceStep(isDone: { done.contains($0) }) == nil)
    }

    @Test func aDoneCardStillCelebratingCantStallTheRebalance() {
        let ids = (0..<6).map { _ in UUID() }
        var done: Set<UUID> = []
        var grid = HabitColumns(ordered: ids, isDone: { done.contains($0) })   // 0 1 / 2 3 / 4 5
        // Bottom-left done, then top-left before the first one settles
        done = [ids[4], ids[0]]
        grid.fall(ids[4], isDone: { done.contains($0) })
        // Left column is out of order (0 done above 2 open): no open-for-open swap
        #expect(grid.rebalanceStep(isDone: { done.contains($0) }) == nil)

        // Then top-left settles, and the grid balances
        grid.fall(ids[0], isDone: { done.contains($0) })
        while grid.rebalanceStep(isDone: { done.contains($0) }) != nil {}
        #expect(grid.columns[0] == [ids[2], ids[3], ids[4]])
        #expect(grid.columns[1] == [ids[1], ids[5], ids[0]])
    }

    /// Three completions in close succession froze the app until iOS killed it
    /// (0x8BADF00D, Nov 2026): each settle ran while later cards were done but
    /// unsettled. Every sequence on an 11-card grid has to finish; the bound
    /// makes a regression fail here instead of hanging the test run.
    @Test func threeQuickCompletionsAlwaysSettle() {
        let ids = (0..<11).map { _ in UUID() }
        for a in ids.indices {
            for b in ids.indices where b != a {
                for c in ids.indices where c != a && c != b {
                    let marks = [ids[a], ids[b], ids[c]]
                    let done = Set(marks)
                    var grid = HabitColumns(ordered: ids, isDone: { _ in false })
                    for id in marks {
                        grid.fall(id, isDone: done.contains)
                        var steps = 0
                        while steps <= ids.count, grid.rebalanceStep(isDone: done.contains) != nil {
                            steps += 1
                        }
                        #expect(steps <= ids.count, "stuck after \(a), \(b), \(c)")
                    }
                    #expect(Set(grid.rows) == Set(ids) && grid.rows.count == ids.count)
                }
            }
        }
    }

    @Test func onlyCardsChangingRowAndColumnCountAsDiagonal() {
        let ids = (0..<4).map { _ in UUID() }
        let before = HabitColumns(ordered: ids, isDone: { _ in false })   // 0 1 / 2 3
        var after = before
        after.columns = [[ids[2], ids[1]], [ids[0], ids[3]]]
        // 2 rises and 0 crosses (straight); 1 goes across and down
        #expect(before.diagonalMoves(to: after) == [ids[1]])
    }

    @Test func undoneHabitRisesOffThePileAndTheGridRebalances() {
        let ids = (0..<5).map { _ in UUID() }
        var done: Set<UUID> = [ids[3], ids[4]]
        var grid = HabitColumns(ordered: ids, isDone: { done.contains($0) })
        // Open first, then done, dealt left-right: 0 1 / 2 3 / 4
        #expect(grid.columns[0] == [ids[0], ids[2], ids[4]])
        #expect(grid.columns[1] == [ids[1], ids[3]])

        // Undo the right column's done one: already just above nothing, stays
        done.remove(ids[3])
        grid.fall(ids[3], isDone: { done.contains($0) })
        #expect(grid.columns[1] == [ids[1], ids[3]])
        #expect(grid.imbalance(isDone: { done.contains($0) }) == nil)

        // A done card can't sit above an open one in the other column
        done.insert(ids[1])
        grid.fall(ids[1], isDone: { done.contains($0) })
        #expect(grid.columns[1] == [ids[3], ids[1]])
        #expect(grid.imbalance(isDone: { done.contains($0) }) == nil)
        done.insert(ids[3])
        grid.fall(ids[3], isDone: { done.contains($0) })
        #expect(grid.rebalanceStep(isDone: { done.contains($0) }) == ids[3])
        #expect(grid.columns[0] == [ids[2], ids[3], ids[4]])
        #expect(grid.columns[1] == [ids[0], ids[1]])
        #expect(grid.rows == [ids[2], ids[0], ids[3], ids[1], ids[4]])
        #expect(grid.rebalanceStep(isDone: { done.contains($0) }) == nil)
    }
}
}

// MARK: - Sound

@Suite
struct TonePlaybackTests {
    /// play() on a running engine whose graph has come apart raises "player
    /// started when in a disconnected state", which took the app down with it.
    @Test func aRefusedToneIsSkippedNotACrash() throws {
        let engine = AVAudioEngine(), node = AVAudioPlayerNode()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441))
        buffer.frameLength = 441
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        #expect(SoundManager.play(buffer, on: node, after: 0))
        #expect(SoundManager.play(buffer, on: node, after: 0.05))

        node.stop()
        engine.disconnectNodeOutput(node)
        #expect(engine.isRunning)
        #expect(!SoundManager.play(buffer, on: node, after: 0))
    }
}

// MARK: - Keeping history

extension ContinuumSerializedTests {
@MainActor
@Suite(.serialized)
struct HistorySafetyTests {
    let container: ModelContainer
    let file = URL.temporaryDirectory.appending(path: "vault-\(UUID().uuidString).json")
    let days: Set<Int> = [20261101, 20261102, 20261104]
    var context: ModelContext { container.mainContext }

    init() throws {
        ContinuumDay.calendar = utc
        container = try ModelContainer(
            for: Habit.self, CompletionMark.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    private func addHabit(_ name: String = "Run") -> Habit {
        let habit = Habit(name: name, order: 3, reminderEnabled: true, reminderHour: 7)
        context.insert(habit)
        habit.setCompletedKeys(days)
        return habit
    }

    /// What iOS does on an iCloud sign-out: every row goes, marks included.
    private func wipeStore() throws {
        for habit in try context.fetch(FetchDescriptor<Habit>()) { context.delete(habit) }
        for mark in try context.fetch(FetchDescriptor<CompletionMark>()) { context.delete(mark) }
        try context.save()
    }

    @Test func aWipedStoreIsNoticedAndRestored() throws {
        let vault = HistoryVault(file: file)
        let id = addHabit().id
        #expect(vault.check(in: context).isEmpty)
        try wipeStore()

        // A new launch, twice: an empty store must never empty the copy
        _ = HistoryVault(file: file).check(in: context)
        let lost = HistoryVault(file: file).check(in: context)
        #expect(lost.map(\.id) == [id] && lost.first?.days == days)

        vault.restore(lost, in: context)
        let back = try #require(try context.fetch(FetchDescriptor<Habit>()).first)
        #expect(back.id == id && back.name == "Run" && back.order == 3)
        #expect(back.completedDayKeys == days)
        #expect(back.reminderEnabled && back.reminderHour == 7)
        #expect(try context.fetch(FetchDescriptor<CompletionMark>()).count == days.count)
        #expect(vault.check(in: context).isEmpty)
    }

    @Test func anOverwrittenHistoryIsNoticed() throws {
        let vault = HistoryVault(file: file)
        let habit = addHabit()
        _ = vault.check(in: context)
        // Another device's old copy wins, with no mark saying anyone removed days
        habit.completedDatesArray = [ContinuumDay.storageDate(for: 20261104)]
        let lost = vault.check(in: context)
        #expect(lost.first?.days == [20261101, 20261102])
        vault.restore(lost, in: context)
        #expect(habit.completedDayKeys == days)
    }

    @Test func removalsOnPurposeAreNotLosses() throws {
        let vault = HistoryVault(file: file)
        let undone = addHabit("Undo"), erased = addHabit("Erase"), deleted = addHabit("Delete")
        _ = vault.check(in: context)

        undone.setCompleted(false, forDayKey: 20261104)
        erased.resetProgress()
        CompletionLedger.deleteMarks(for: [deleted.id], in: context)
        vault.forget([deleted.id])
        context.delete(deleted)
        #expect(vault.check(in: context).isEmpty)
    }

    @Test func iRemovedItStopsTheOffer() throws {
        let vault = HistoryVault(file: file)
        _ = addHabit()
        _ = vault.check(in: context)
        try wipeStore()
        vault.accept(vault.check(in: context))
        #expect(vault.check(in: context).isEmpty)
    }

    @Test func deletingEverythingLeavesNoCopy() throws {
        let vault = HistoryVault(file: file)
        let one = addHabit("One")
        _ = addHabit("Two")
        _ = vault.check(in: context)
        vault.forget([one.id])      // leaves a previous copy
        vault.forgetAll()
        try wipeStore()
        #expect(vault.check(in: context).isEmpty)
        let name = file.deletingPathExtension().lastPathComponent
        let files = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        #expect(files.filter { $0.hasPrefix(name) } == [file.lastPathComponent])
    }

    @Test func aDamagedCopyIsNotWrittenOver() throws {
        try Data("not json".utf8).write(to: file)
        _ = addHabit()
        #expect(HistoryVault(file: file).check(in: context).isEmpty)
        #expect(try Data(contentsOf: file) == Data("not json".utf8))
    }

    /// Deleted on the phone: the iPad gets the deletes and the one mark left
    /// behind, and its own vault still has the habit.
    @Test func aHabitDeletedOnAnotherDeviceIsNotALoss() throws {
        let iPad = HistoryVault(file: file)
        let gone = addHabit("Gone"), kept = addHabit("Kept")
        _ = iPad.check(in: context)
        CompletionLedger.deleteMarks(for: [gone.id], in: context)
        context.delete(gone)
        try context.save()
        #expect(iPad.check(in: context).isEmpty)

        // Nor does that mark hide a real loss of the others later
        let id = kept.id
        try wipeStore()
        #expect(iPad.check(in: context).map(\.id) == [id])
    }

    @Test func twoRestoredCopiesAreNeverATieForDedupe() throws {
        let vault = HistoryVault(file: file)
        let created = addHabit().createdAt
        _ = vault.check(in: context)
        var restored: [Date] = []
        for _ in 0..<2 {
            try wipeStore()
            vault.restore(HistoryVault(file: file).check(in: context), in: context)
            restored.append(try #require(try context.fetch(FetchDescriptor<Habit>()).first).createdAt)
        }
        // The original, if it comes back, is the oldest and so the one kept
        #expect(restored[0] != restored[1] && restored.allSatisfy { $0 > created })
    }

    @Test func aDayRemovedElsewhereStaysRemovedAfterARestore() throws {
        let vault = HistoryVault(file: file)
        let id = addHabit().id
        _ = vault.check(in: context)
        try wipeStore()
        vault.restore(vault.check(in: context), in: context)
        // The other device's earlier un-mark arrives after the restore
        context.insert(CompletionMark(habitId: id, dayKey: 20261104, isCompleted: false,
                                      modifiedAt: Date().addingTimeInterval(-3600)))
        let habits = try context.fetch(FetchDescriptor<Habit>())
        CompletionLedger.reconcile(habits: habits, in: context)
        #expect(habits.first?.completedDayKeys == [20261101, 20261102])
        #expect(vault.check(in: context).isEmpty)
    }

    @Test func aDayUnderAnotherCalendarNeverEntersTheCopy() throws {
        let vault = HistoryVault(file: file)
        let habit = addHabit()
        habit.setCompleted(true, forDayKey: 25691105)
        _ = vault.check(in: context)
        CompletionLedger.repairDays(in: context)
        habit.migrateToCanonicalStorage()
        #expect(habit.completedDayKeys.contains(20261105))
        #expect(vault.check(in: context).isEmpty)
    }

    @Test func changingThePhonesCalendarKeepsTheSameDays() {
        let now = date(2026, 11, 9)
        for id in [Calendar.Identifier.gregorian, .buddhist, .japanese, .persian, .islamicUmmAlQura] {
            var cal = Calendar(identifier: id)
            cal.timeZone = utc.timeZone
            #expect(ContinuumDay.key(for: now, calendar: cal) == 20261109)
        }
    }

    @Test func daysKeptUnderAnotherCalendarAreRepaired() {
        for id in [Calendar.Identifier.buddhist, .japanese, .persian, .islamicUmmAlQura] {
            var cal = Calendar(identifier: id)
            cal.timeZone = utc.timeZone
            // The key as older versions made it
            let c = cal.dateComponents([.year, .month, .day], from: date(2026, 11, 9))
            let oldKey = c.year! * 10_000 + c.month! * 100 + c.day!
            #expect(oldKey != 20261109)
            #expect(ContinuumDay.repaired(oldKey) == 20261109, "\(id)")

            let habit = Habit(name: "Run")
            context.insert(habit)
            habit.setCompleted(true, forDayKey: oldKey)
            CompletionLedger.repairDays(in: context)
            #expect(habit.migrateToCanonicalStorage())
            CompletionLedger.reconcile(habits: [habit], in: context)
            #expect(habit.completedDayKeys == [20261109], "\(id)")
            #expect(!habit.migrateToCanonicalStorage())
        }
        #expect(ContinuumDay.repaired(20261109) == 20261109)
    }
}
}

@Suite(.serialized)
struct FinaleTests {
    @Test("The finale's mandala is everyone's four weeks, in square rings, the same eight ways")
    @MainActor func mandala() {
        let none = [Bool](repeating: false, count: 28), all = [Bool](repeating: true, count: 28)
        let finale = Finale(cards: [.init(id: UUID(), progress: 0.5, days: all), .init(id: UUID(), progress: 0, days: none)])
        #expect(finale.rings.count == 4)
        #expect(finale.rings.allSatisfy { $0.card == 0 })
        let many = Finale(cards: (0..<20).map { _ in .init(id: UUID(), progress: 0.5, days: all) })
        #expect(many.rings.count == Finale.maxRings)

        // A square ring r out has 8r squares, each once
        for r in 1...20 {
            let ring = Finale.ring(r)
            #expect(ring.count == 8 * r)
            #expect(Set(ring.map { "\($0.x),\($0.y)" }).count == ring.count)
        }

        // Every pattern of a week is mirrored the same eight ways
        for pattern in 0..<128 {
            let week = (0..<7).map { pattern >> $0 & 1 == 1 }
            for r in 1...12 {
                for spot in Finale.ring(r) {
                    let lit = Finale.isLit(spot, ring: r, done: week)
                    for mirror in [Finale.Spot(x: -spot.x, y: spot.y), Finale.Spot(x: spot.x, y: -spot.y), Finale.Spot(x: spot.y, y: spot.x)] {
                        #expect(Finale.isLit(mirror, ring: r, done: week) == lit)
                    }
                }
                // A full week lights the whole ring, an empty one none of it
                if pattern == 127 { #expect(Finale.ring(r).allSatisfy { Finale.isLit($0, ring: r, done: week) }) }
                if pattern == 0 { #expect(!Finale.ring(r).contains { Finale.isLit($0, ring: r, done: week) }) }
            }
        }

        // Done squares land on their own habit's lit squares, the rest on unlit ones
        let half = (0..<28).map { $0 % 2 == 0 }
        let mixed = Finale(cards: [.init(id: UUID(), progress: 0.3, days: half), .init(id: UUID(), progress: 0.9, days: all)])
        for (c, card) in mixed.cards.enumerated() {
            for cell in 0..<28 {
                let spot = mixed.targets[c][cell]
                let r = max(abs(spot.x), abs(spot.y))
                #expect(r >= 1 && r <= mixed.rings.count)
                let ring = mixed.rings[r - 1]
                let lit = Finale.isLit(spot, ring: r, done: ring.done)
                if card.days[27 - cell] { #expect(lit && ring.card == c) } else { #expect(!lit) }
            }
        }
    }
}
