//
//  ContentView.swift
//  continuum
//
//  Created by Ryan Frigo on 10/6/25.
//

import SwiftUI
import SwiftData
import CoreData
import StoreKit
#if canImport(Inject)
import Inject
#endif

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Habit.order)]) private var allHabits: [Habit]
    /// Everything the home screen, widget and header count: archived habits
    /// keep their history but sit out of all of it.
    private var habits: [Habit] { allHabits.filter { !$0.isArchived } }

    @State private var showingAdd = false
    @State private var newHabitName: String = ""
    @State private var refreshTrigger = false
    @State private var showingSettings = false
    @State private var showingOnboarding = false

    // Celebration state. Milestones, records and health now celebrate inside
    // the habit's own tile; only graduation and the app-wide moments take over
    // the screen.
    @State private var tileCelebrations: [UUID: TileCelebration] = [:]
    /// Bumped when the day's last habit is done: every card sweeps a glint.
    @State private var perfectDaySweep = 0
    @State private var lastPerfectDaySweepKey: Int?

    // Reminder opt-in, asked once after the first completion
    @AppStorage("hasAskedForReminders") private var hasAskedForReminders = false
    @State private var showReminderPrompt = false
    @State private var pendingReminderPrompt = false

    // Graduation state
    @State private var showGraduation = false
    @State private var graduationHabitName: String = ""
    @State private var graduationHabit: Habit? = nil
    @State private var recordAccent: Color = HabitPalette.accent

    // Share state
    @State private var shareImage: UIImage? = nil
    @State private var showShareSheet = false

    // Stats state
    @State private var statsHabit: Habit? = nil
    @State private var renamingHabit: Habit? = nil
    @State private var renameText = ""
    @State private var historyHabit: Habit? = nil
    @State private var deletingHabit: Habit? = nil
    @State private var erasingHabit: Habit? = nil
    @State private var showOverallStats = false
    /// The title over the grid: theirs to change, "continuum" until they do.
    @AppStorage("homeTitle") private var homeTitle = "continuum"
    @State private var editingTitle = false
    /// History the store has lost, offered back from the app's own copy.
    @State private var missingHistory: [VaultHabit] = []
    @State private var offeringRestore = false
    /// Asked once per launch; "Not now" asks again next time.
    @State private var restoreOffered = false
    @State private var checkingHistory = false
    /// When iCloud last finished delivering, since the app came forward.
    @State private var lastImport: Date?
    /// Seconds spent waiting for that.
    @State private var importWait = 0
    @State private var titleDraft = ""

    // Perfect day / perfect week state
    @State private var showPerfectDay = false
    @State private var showPerfectWeek = false
    /// The day's last habit: every card breaks up into one mandala and back.
    @State private var finale: Finale?
    /// From the last completion until the finale is over. It puts the cards
    /// in their places itself, so none sinks on its own meanwhile.
    @State private var finaleDue = false
    @State private var cardFrames = CardFrames()

    @AppStorage("hasCompletedOnboarding") private var onboardingCompleted = false
    @AppStorage("hasCompletedWalkthrough") private var walkthroughCompleted = false
    @AppStorage("habitsFormedCount") private var habitsFormedCount = 0
    @AppStorage("reviewRequestedForMilestone") private var reviewRequestedForMilestone = 0
    // Frequency gates so celebrations stay special instead of daily nags
    @AppStorage("lastPerfectDayCelebrationKey") private var lastPerfectDayCelebrationKey = 0
    /// Minor milestones and comebacks: at most one a day across every habit.
    @AppStorage("lastMinorMilestoneCelebrationKey") private var lastSmallMomentKey = 0
    // Defer the StoreKit review sheet until the 21-day celebration is dismissed
    @State private var pendingReviewRequest = false
    @State private var showWalkthrough = false
    @Environment(\.requestReview) private var requestReview
    // One-time "how's it going?" five days after the first habit
    @AppStorage("hasShownCheckIn") private var hasShownCheckIn = false
    @State private var showCheckIn = false

    #if canImport(Inject)
    @ObserveInjection var inject
    #endif

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    @AppStorage(HabitSort.storageKey) private var habitSort: HabitSort = .manual

    /// The on-screen order, re-taken only at moments people expect a change
    /// (launch, coming back, a new day, a new sort or habit). A completion
    /// moves the % but never the cards.
    @State private var frozenOrder: [UUID] = []

    /// Where each card sits: two columns, done habits under open ones.
    /// Changed only through `settle(_:)` and `refreshOrder()`.
    @State private var grid = HabitColumns(ordered: [], isDone: { _ in false })
    /// The card's gold moment plus its fade (HabitCardView successHold + doneFade).
    private let sinkDelay: Double = 2.8
    /// Per card, 0 → 1 while it breaks up to change slot.
    @State private var dissolve: [UUID: Double] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sortedHabits: [Habit] {
        let byID = Dictionary(habits.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let placed = grid.rows.compactMap { byID[$0] }
        // Anything not placed yet (it arrived between refreshes) goes last
        let rest = habitSort.sorted(habits, keeping: frozenOrder).filter { !grid.contains($0.id) }
        return placed + rest
    }

    private func isDoneToday(_ id: UUID) -> Bool {
        habits.first { $0.id == id }?.isCompletedToday ?? false
    }

    /// Gravity and balance in one move: the card falls onto (or rises off)
    /// the done pile in its column and, if a done card would then sit above
    /// an open one in the other column, crosses over. Cards that can stay
    /// in line slide straight up, down or across; the card itself, and any
    /// that would have to go diagonally, break up and re-form instead.
    private func settle(_ habitID: UUID) {
        Task { @MainActor in
            await relocate(habitID) { grid in
                grid.fall(habitID, isDone: isDoneToday)
                while grid.rebalanceStep(isDone: isDoneToday) != nil {}
            }
        }
    }

    /// Undo: back to its place in the sort order, the whole grid dealt
    /// fresh — open habits in order, then done ones.
    private func resort(_ habitID: UUID) {
        Task { @MainActor in
            await relocate(habitID) { grid in
                let ordered = habitSort.sorted(habits, keeping: frozenOrder).map(\.id)
                grid = HabitColumns(ordered: ordered, isDone: isDoneToday)
            }
        }
    }

    private func relocate(_ habitID: UUID, _ change: (inout HabitColumns) -> Void) async {
        var next = grid
        change(&next)
        guard next != grid else { return }
        guard !reduceMotion else {
            withAnimation(.easeInOut(duration: 0.35)) { grid = next }
            return
        }
        let breaking = [habitID] + grid.diagonalMoves(to: next).filter { $0 != habitID }
        SoundManager.shared.playDissolve()
        withAnimation(.easeIn(duration: 0.4)) { for id in breaking { dissolve[id] = 1 } }
        try? await Task.sleep(for: .milliseconds(400))
        // Re-derive from the grid as it is now, in case another move landed
        withAnimation(.smooth(duration: 0.5)) { change(&grid) }
        try? await Task.sleep(for: .milliseconds(450))
        SoundManager.shared.playReform()
        withAnimation(.easeOut(duration: 0.45)) { for id in breaking { dissolve[id] = 0 } }
    }

    private func refreshOrder() {
        frozenOrder = habitSort.sorted(habits).map(\.id)
        grid = HabitColumns(ordered: frozenOrder, isDone: isDoneToday)
    }

    private var hasHabits: Bool {
        !habits.isEmpty
    }

    private var completedTodayCount: Int {
        habits.filter { $0.isCompletedToday }.count
    }

    private var allCompletedToday: Bool {
        hasHabits && completedTodayCount == habits.count
    }

    /// Every habit pooled: total days done over total days counted, so a
    /// two-day-old habit at 100% can't outvote a year-old one.
    private var overall: (now: ConsistencyTally, weekAgo: ConsistencyTally) {
        let today = ContinuumDay.todayKey()
        return habits.reduce((ConsistencyTally(), ConsistencyTally())) { sum, habit in
            let keys = habit.completedDayKeys
            return (sum.0 + HabitMath.consistency(completed: keys, todayKey: today),
                    sum.1 + HabitMath.consistencyWeekAgo(completed: keys, todayKey: today))
        }
    }

    /// Where the habits sit on the ramp, averaged: the home screen's colour.
    private var overallHealth: Double {
        HabitMath.colorProgress(habits.map(\.completedDayKeys), todayKey: ContinuumDay.todayKey())
    }

    var body: some View {
        ZStack {
            // Ambient living background
            AmbientBackgroundView(healthPercentage: overallHealth)

            // Floating particles
            FloatingParticlesView(
                particleCount: 25,
                baseColor: HabitPalette.color(overallHealth)
            )
            .opacity(0.6)

            // Main content
            NavigationStack {
                ZStack {
                    Color.clear // Transparent to show ambient background

                    if hasHabits {
                        habitGridView
                    } else if onboardingCompleted {
                        emptyStateView
                    }



                    // Walkthrough overlay
                    if showWalkthrough {
                        WalkthroughOverlay {
                            walkthroughCompleted = true
                            showWalkthrough = false
                        }
                        .transition(.opacity)
                        .zIndex(99)
                    }

                    if showPerfectDay {
                        PerfectDayOverlay(
                            habitCount: habits.count,
                            accent: HabitPalette.color(overallHealth),
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.3)) {
                                    showPerfectDay = false
                                }
                            }
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        .zIndex(98)
                    }

                    if showReminderPrompt {
                        ReminderPromptView(
                            accent: HabitPalette.color(overallHealth),
                            onEnable: { time in
                                UsageReporter.shared.note(.remindersOn)
                                enableRemindersForAll(at: time)
                            },
                            onDismiss: {
                                if !habits.contains(where: \.reminderEnabled) {
                                    UsageReporter.shared.note(.remindersDeclined)
                                }
                                hasAskedForReminders = true
                                withAnimation(.easeOut(duration: 0.25)) { showReminderPrompt = false }
                            }
                        )
                        .transition(.opacity)
                        .zIndex(104)
                    }

                    if showGraduation {
                        HabitGraduationOverlay(
                            habitName: graduationHabitName,
                            percent: graduationHabit?.consistency.percent ?? HabitMath.strongPercent,
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.3)) {
                                    showGraduation = false
                                }
                            },
                            onShare: {
                                if let habit = graduationHabit {
                                    shareImage = ShareCardGenerator.generateImage(habit: habit, format: .story)
                                    showGraduation = false
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                        showShareSheet = true
                                    }
                                }
                            }
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        .zIndex(101)
                    }

                    if showPerfectWeek {
                        PerfectWeekOverlay(
                            habitCount: habits.count,
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.3)) {
                                    showPerfectWeek = false
                                }
                            }
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        .zIndex(98)
                    }

                }
            }

            if let finale {
                FinaleView(finale: finale, frames: cardFrames)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let image = shareImage {
                ShareSheet(items: AppStoreLink.shareItems(with: image))
            }
        }
        .sheet(isPresented: $showOverallStats) {
            OverallStatsView(habits: habits)
        }
        .sheet(item: $statsHabit) { habit in
            HabitStatsView(habit: habit)
        }
        .sheet(item: $renamingHabit) { habit in
            RenameHabitSheet(
                habitName: $renameText,
                accent: HabitPalette.color(habit.colorProgress)
            ) { newName in
                handleHabitAction(.rename(newName), for: habit)
                renamingHabit = nil
            } onCancel: {
                renamingHabit = nil
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $historyHabit) { habit in
            HabitHistoryEditView(habit: habit) {
                historyHabit = nil
            } onSave: {
                syncHabitToWidget(habit)
                // Marking today in history must silence today's reminder too
                syncNotifications()
                // and move the card if today's done state changed
                refreshOrder()
                historyHabit = nil
            }
            // Edits apply to the model live — swipe-dismiss would silently keep
            // them while skipping both CANCEL's restore and SAVE's widget sync
            .interactiveDismissDisabled()
        }
        .alert("Some history is missing", isPresented: $offeringRestore) {
            Button("Restore") { restoreMissingHistory() }
            Button("I removed it", role: .destructive) { HistoryVault.shared.accept(missingHistory) }
            Button("Not now", role: .cancel) { }
        } message: {
            let days = missingHistory.reduce(0) { $0 + $1.days.count }
            let names = missingHistory.prefix(3).map(\.name).joined(separator: ", ")
            let more = missingHistory.count > 3 ? " and \(missingHistory.count - 3) more" : ""
            Text("\(days) \(days == 1 ? "day" : "days") done in \(names)\(more) can't be found. This can happen when iCloud is signed out or turned off. Continuum kept its own copy.")
        }
        .alert("Change title", isPresented: $editingTitle) {
            TextField("continuum", text: $titleDraft)
            Button("Save") {
                // Cleared means back to the app's own name
                let title = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                homeTitle = title.isEmpty ? "continuum" : title
            }
            Button("Cancel", role: .cancel) { }
        }
        .confirmationDialog("Delete Habit", isPresented: isPresent($deletingHabit),
                            titleVisibility: .visible, presenting: deletingHabit) { habit in
            Button("Delete", role: .destructive) { handleHabitAction(.delete, for: habit) }
            Button("Cancel", role: .cancel) { }
        } message: { habit in
            Text("Delete \"\(habit.name)\" and its history? This can't be undone.")
        }
        .confirmationDialog("Erase History", isPresented: isPresent($erasingHabit),
                            titleVisibility: .visible, presenting: erasingHabit) { habit in
            Button("Erase", role: .destructive) { handleHabitAction(.reset, for: habit) }
            Button("Cancel", role: .cancel) { }
        } message: { habit in
            Text("Erase all history for \"\(habit.name)\"? This cannot be undone.")
        }
        .sheet(isPresented: $showingAdd) {
            AddHabitSheet(
                newHabitName: $newHabitName,
                healthColor: HabitPalette.color(overallHealth),
                habitCount: habits.count
            ) { name in
                addHabit(name: name)
                showingAdd = false
            } onCancel: {
                showingAdd = false
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showCheckIn) {
            FeedbackSheet(kind: .checkin)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .onDisappear {
                    // Settings can restore archived habits, reorder or re-sort
                    refreshOrder()
                    syncAllHabitsToWidget()
                    syncNotifications()
                    if !walkthroughCompleted && !showWalkthrough {
                        showWalkthrough = true
                    }
                }
        }
        .fullScreenCover(isPresented: $showingOnboarding) {
            OnboardingView(isPresented: $showingOnboarding) { selectedHabits in
                onboardingCompleted = true
                createSelectedHabits(selectedHabits)
                reportUsage()
                // Show walkthrough after onboarding
                if !walkthroughCompleted {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        withAnimation(.easeOut(duration: 0.3)) {
                            showWalkthrough = true
                        }
                    }
                }
            }
        }
        .onAppear {
            if !onboardingCompleted {
                showingOnboarding = true
            }
            migrateAllHabitDates()      // legacy midnight dates → canonical (timezone-safe)
            dedupeHabits()              // merge CloudKit sync duplicates
            reconcileCompletions()      // per-day ledger → arrays (after dedupe)
            applyPendingWidgetToggles() // reconcile completions made from the widget
            initializeHabitOrders()
            refreshOrder()
            syncAllHabitsToWidget()
            syncNotifications()
            NotificationManager.shared.clearBadge()
            refreshTrigger.toggle()
            reportUsage()
            checkHistory()
        }
        // Added, archived or deleted habits re-sort; completions don't
        .onChange(of: habits.map(\.id)) { refreshOrder() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            // Merge widget taps and synced changes first, so the order sees them
            applyPendingWidgetToggles()
            dedupeHabits()
            reconcileCompletions()
            refreshOrder()
            syncAllHabitsToWidget()
            refreshTrigger.toggle()
            syncNotifications()
            NotificationManager.shared.clearBadge()
            reportUsage()
            checkHistory()
            maybeShowCheckIn()
        }
        // Someone who sets up and never returns still counts toward the funnel
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            // Save what was just marked: autosave may not get its turn
            try? modelContext.save()
            _ = HistoryVault.shared.check(in: modelContext)
            lastImport = nil
            importWait = 0
            reportUsage()
        }
        // CloudKit delivered changes while the app is open: merge them before
        // the last-writer-wins array value sticks on screen
        .onReceive(
            NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)
                .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
        ) { _ in
            dedupeHabits()
            if reconcileCompletions() {
                syncAllHabitsToWidget()
                syncNotifications()
                refreshTrigger.toggle()
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSPersistentCloudKitContainer.eventChangedNotification)
                .receive(on: DispatchQueue.main)
        ) { note in
            let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event
            if let event, event.type == .import, event.succeeded { lastImport = event.endDate }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
            // App sitting open across midnight: refresh "today" everywhere
            refreshOrder()
            refreshTrigger.toggle()
            syncNotifications()
            syncAllHabitsToWidget()
        }
    }

    // MARK: - Usage + check-in

    private func reportUsage() {
        UsageReporter.shared.report(UsagePlanner.State(
            onboarded: onboardingCompleted,
            hasHabit: hasHabits,
            hasCompletion: habits.contains { !$0.completedDatesArray.isEmpty }
        ), snapshot: hasHabits ? UsageSnapshot.make(
            active: habits.map(\.completedDayKeys),
            archived: allHabits.count - habits.count,
            reminders: habits.filter(\.reminderEnabled).count,
            sort: habitSort.rawValue,
            todayKey: ContinuumDay.todayKey()
        ) : nil)
    }

    private var isPresentingSomething: Bool {
        showingAdd || showingSettings || showingOnboarding || showWalkthrough
            || showPerfectDay || showPerfectWeek || showReminderPrompt || showGraduation
            || showShareSheet || statsHabit != nil || renamingHabit != nil || historyHabit != nil || showOverallStats || editingTitle || offeringRestore || pendingReviewRequest
            || showCheckIn || deletingHabit != nil || erasingHabit != nil
    }

    /// Asked once, five days after the first habit: before the first review
    /// request (7 days done), so an unhappy person has a private place to say so first.
    private func maybeShowCheckIn() {
        guard !hasShownCheckIn, onboardingCompleted,
              let first = habits.map(\.createdAt).min(),
              Date().timeIntervalSince(first) >= 5 * 86_400 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard !hasShownCheckIn, !isPresentingSomething else { return }
            hasShownCheckIn = true
            showCheckIn = true
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 32) {
            Spacer()

            // Animated icon
            ZStack {
                // Outer rings
                Circle()
                    .stroke(HabitPalette.accent.opacity(0.2), lineWidth: 1)
                    .frame(width: 120, height: 120)

                Circle()
                    .stroke(HabitPalette.accent.opacity(0.3), lineWidth: 1)
                    .frame(width: 90, height: 90)

                // Center icon
                Image(systemName: "plus")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(HabitPalette.accent)
            }

            VStack(spacing: 12) {
                Text("No habits yet")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)

                Text("Add your first habit.\nMiss a day and nothing resets.")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
            }

            Button {
                newHabitName = ""
                showingAdd = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Add Habit")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(HabitPalette.accent)
                )
            }

            Spacer()
        }
    }

    // MARK: - Habit Grid

    private var habitGridView: some View {
        let overall = self.overall
        return ScrollView {
            VStack(spacing: 0) {
                ConsistencyHeader(
                    tally: overall.now,
                    trend: HabitMath.trend(now: overall.now, weekAgo: overall.weekAgo),
                    doneToday: completedTodayCount,
                    habitCount: habits.count,
                    accent: HabitPalette.color(overallHealth)
                )
                .contentShape(Rectangle())
                .onTapGesture { showOverallStats = true }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Shows consistency over time")
                .padding(.horizontal, 26)
                .padding(.top, 4)
                .padding(.bottom, 14)

                // Habits grid
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(sortedHabits) { habit in
                        HabitCardView(
                            habit: habit,
                            refreshTrigger: refreshTrigger,
                            completedTodayCount: completedTodayCount,
                            habitCount: habits.count,
                            perfectDaySweep: perfectDaySweep,
                            dissolve: dissolve[habit.id] ?? 0,
                            onAction: { action in
                                handleHabitAction(action, for: habit)
                            },
                            onCompletion: { completed, dayKey in
                                checkForMilestones(habit: habit, completed: completed, dayKey: dayKey)
                            },
                            celebration: tileCelebrations[habit.id],
                            onCelebrationTap: {
                                tileCelebrations[habit.id] = nil
                                shareImage = ShareCardGenerator.generateImage(habit: habit, format: .story)
                                showShareSheet = true
                            }
                        )
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrames.frames[habit.id] = $0 }
                        // No drag-reorder here: long press is the completion
                        // gesture. Reordering lives in Settings → Reorder Habits.
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 100) // Extra padding for tab bar safety
            }
        }
        // Scroll (and bounce) only once the habits outgrow the screen
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    SoundManager.shared.triggerSelectionHaptic()
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                .accessibilityLabel("Settings")
            }
            .hidingSharedBackground()

            ToolbarItem(placement: .principal) {
                Button {
                    SoundManager.shared.triggerSelectionHaptic()
                    titleDraft = homeTitle
                    editingTitle = true
                } label: {
                    Text(homeTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.3))
                        .lineLimit(1)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Changes this title")
            }
            .hidingSharedBackground()

            ToolbarItem(placement: .primaryAction) {
                Button {
                    SoundManager.shared.triggerSelectionHaptic()
                    newHabitName = ""
                    showingAdd = true
                } label: {
                    let buttonColor = HabitPalette.color(overallHealth)
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(buttonColor)
                        .shadow(color: buttonColor.opacity(0.3), radius: 8)
                }
                .accessibilityLabel("Add habit")
            }
            .hidingSharedBackground()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.clear, for: .navigationBar)
    }

    // MARK: - Actions

    private func handleHabitAction(_ action: HabitAction, for habit: Habit) {
        switch action {
        case .reset:
            habit.resetProgress()
            resort(habit.id)
            syncHabitToWidget(habit)
            syncNotifications()
        case .setStreak(let n):
            habit.setCurrentStreak(n)
            syncHabitToWidget(habit)
            syncNotifications()
        case .editName:
            renameText = habit.name
            renamingHabit = habit
        case .editHistory:
            historyHabit = habit
        case .confirmDelete:
            deletingHabit = habit
        case .confirmErase:
            erasingHabit = habit
        case .rename(let newName):
            habit.name = newName
            syncHabitToWidget(habit)
            // Pending reminders still carry the old name — rebuild them
            syncNotifications()
        case .delete:
            // @Query may not drop the habit synchronously; plan without it
            NotificationManager.shared.sync(habits: habits.filter { $0.id != habit.id })
            // Clean up widget data
            var allIds = HabitDataManager.shared.getAllHabitIds()
            allIds.removeAll { $0 == habit.id }
            HabitDataManager.shared.saveAllHabitIds(allIds)
            HabitDataManager.shared.removeHabitData(for: habit.id)
            HabitDataManager.shared.updateWidgetTimeline()
            CompletionLedger.deleteMarks(for: [habit.id], in: modelContext)
            HistoryVault.shared.forget([habit.id])
            modelContext.delete(habit)
            try? modelContext.save()
        case .archive:
            habit.archivedAt = Date()
            try? modelContext.save()
            syncAllHabitsToWidget()
            syncNotifications()
        case .share:
            shareImage = ShareCardGenerator.generateImage(habit: habit, format: .story)
            showShareSheet = true
        case .stats:
            statsHabit = habit
        }
    }

    private func isPresent(_ item: Binding<Habit?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func addHabit(name: String) {
        let habit = Habit(name: name)
        habit.order = (allHabits.map { $0.order ?? 0 }.max() ?? -1) + 1
        modelContext.insert(habit)
        try? modelContext.save()
        syncHabitToWidget(habit)
        SoundManager.shared.playAddHabit()
    }

    private func checkForMilestones(habit: Habit, completed: Bool, dayKey: Int) {
        // Completion silences today's nudges and disarms tomorrow's evening
        // alert; undo restores them. The planner derives both from the new state.
        syncNotifications()

        // Done today: stay put through the celebration, then sink.
        // Undone: back up to its place.
        let habitID = habit.id
        if completed && dayKey == ContinuumDay.todayKey() {
            DispatchQueue.main.asyncAfter(deadline: .now() + sinkDelay) {
                // By id: the habit may have been deleted in the meantime
                guard isDoneToday(habitID), !finaleDue else { return }
                settle(habitID)
            }
        } else if !completed {
            resort(habitID)
        }

        guard completed else { return }

        // Diff the habit either side of this mark: no remembered "previous"
        // values to go stale overnight or across launches
        let todayKey = ContinuumDay.todayKey()
        let after = habit.completedDayKeys
        let before = after.subtracting([dayKey])

        // Levels fire once per habit. A habit seen for the first time starts
        // from where it already is, so updating doesn't set off a tile for
        // every habit at once.
        let levelKey = "celebratedLevel.\(habit.id.uuidString)"
        let celebratedLevel = UserDefaults.standard.object(forKey: levelKey) as? Int
            ?? MilestoneDetector.level(of: HabitMath.consistency(completed: before, todayKey: todayKey))
            ?? 0

        let events = MilestoneDetector.events(
            before: before,
            after: after,
            markedKey: dayKey,
            todayKey: todayKey,
            isAlreadyGraduated: habit.isGraduated,
            smallMomentShownToday: lastSmallMomentKey == todayKey,
            highestLevelCelebrated: celebratedLevel
        )

        if events.contains(.graduation) {
            if habit.checkAndMarkGraduation() {
                habitsFormedCount += 1
                try? modelContext.save()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                graduationHabitName = habit.name
                graduationHabit = habit
                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                    showGraduation = true
                }
            }
        }

        // One tile moment per completion; the detector lists them highest first
        let tileEvent = events.first { TileCelebration($0, completed: after, todayKey: todayKey) != nil }
        if let tileEvent {
            if tileEvent.isSmallMoment { lastSmallMomentKey = todayKey }
            showTileCelebration(tileEvent, for: habit)
        }
        if case .level(let level)? = tileEvent {
            UserDefaults.standard.set(level, forKey: levelKey)
        } else if UserDefaults.standard.object(forKey: levelKey) == nil {
            UserDefaults.standard.set(celebratedLevel, forKey: levelKey)
        }

        // First completion ever: this is the moment to offer reminders, while
        // the app has just visibly worked. Nothing else brings people back.
        considerReminderPrompt()

        // StoreKit review prompt, never over a celebration. Ask at 7 days done
        // first, then 21. With a tile, ask once it clears; with nothing on
        // screen, ask shortly after; under a full-screen card, wait for a
        // quieter completion. iOS caps this at 3 prompts a year.
        let fullScreenComing = events.contains(.graduation) || (allCompletedToday && habits.count > 1)
        for milestone in [7, 21] where after.count >= milestone && reviewRequestedForMilestone < milestone {
            if tileEvent != nil {
                reviewRequestedForMilestone = milestone
                pendingReviewRequest = true
            } else if !fullScreenComing {
                reviewRequestedForMilestone = milestone
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { requestReview() }
            }
            break
        }

        // Check for perfect day / perfect week (all habits complete).
        // With one habit every completion is "perfect" — the completion
        // animation is celebration enough, so these need 2+ habits.
        if allCompletedToday && habits.count > 1 {
            // Once a day: the glint crosses every card as the completion lands
            if lastPerfectDaySweepKey != ContinuumDay.todayKey() {
                lastPerfectDaySweepKey = ContinuumDay.todayKey()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    perfectDaySweep += 1
                    SoundManager.shared.triggerPerfectDayHaptic()
                }
            }

            // A tile celebration is scheduled 0.8s out, so checking whether one
            // is on screen right now always says "no" — ask the events instead
            var delay: Double = showGraduation ? 3.0
                : (tileEvent != nil ? 0.8 + TileCelebration.duration + 0.4 : 1.2)

            // 7, 14, 21... consecutive perfect days = perfect week(s)
            let perfectRun = HabitMath.consecutivePerfectDays(
                habits: habits.map { ($0.completedDayKeys, ContinuumDay.key(forStorage: $0.createdAt)) },
                asOfKey: ContinuumDay.todayKey()
            )

            let firstToday = lastPerfectDayCelebrationKey != ContinuumDay.todayKey()
            let playsFinale = firstToday && !reduceMotion
            if playsFinale && !finaleDue {
                // Past the completion's own bloom
                let start = max(delay, 2.0)
                finaleDue = true
                Task { @MainActor in await playFinale(after: start) }
                delay = start + Finale.total + 0.2
            }

            if perfectRun > 0 && perfectRun % 7 == 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard !showPerfectWeek else { return }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        showPerfectWeek = true
                    }
                }
            } else if firstToday && !playsFinale {
                // At most once per day — undo/redo must not re-trigger it
                lastPerfectDayCelebrationKey = ContinuumDay.todayKey()
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard !showPerfectDay else { return }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        showPerfectDay = true
                    }
                }
            }
        }
    }

    private func playFinale(after delay: Double) async {
        defer { finaleDue = false }
        try? await Task.sleep(for: .seconds(delay))
        while isPresentingSomething { try? await Task.sleep(for: .seconds(0.3)) }
        // Undone in the meantime: it plays when the day is complete again
        guard allCompletedToday else { return }
        lastPerfectDayCelebrationKey = ContinuumDay.todayKey()

        let ids = habits.map(\.id)
        finale = Finale(cards: sortedHabits.map {
            Finale.Card(id: $0.id, progress: $0.colorProgress, days: $0.historyCompletionFlags())
        })
        SoundManager.shared.playDissolve()
        withAnimation(.easeIn(duration: 0.45)) { for id in ids { dissolve[id] = 1 } }
        try? await Task.sleep(for: .seconds(Finale.gather))
        SoundManager.shared.triggerPerfectDayHaptic()
        try? await Task.sleep(for: .seconds(Finale.hold / 2))
        // Nothing to see move: deal the cards into their places now
        grid = HabitColumns(ordered: habitSort.sorted(habits, keeping: frozenOrder).map(\.id), isDone: isDoneToday)
        try? await Task.sleep(for: .seconds(Finale.hold / 2 + 0.35))
        SoundManager.shared.playReform()
        withAnimation(.easeOut(duration: 0.4)) { for id in ids { dissolve[id] = 0 } }
        try? await Task.sleep(for: .seconds(Finale.fall - 0.35))
        finale = nil
    }

    private func initializeHabitOrders() {
        var needsSave = false
        for (index, habit) in HabitSort.manual.sorted(habits).enumerated() {
            if habit.order == nil {
                habit.order = index
                needsSave = true
            }
        }
        if needsSave { try? modelContext.save() }
    }

    private func createSelectedHabits(_ habitNames: [String]) {
        guard !habitNames.isEmpty else { return }
        for (index, name) in habitNames.enumerated() {
            let habit = Habit(name: name, order: index)
            modelContext.insert(habit)
            syncHabitToWidget(habit)
        }
        try? modelContext.save()
    }

    private func syncHabitToWidget(_ habit: Habit) {
        let habitData = HabitData(from: habit)
        HabitDataManager.shared.saveHabitData(habitData)
        var allIds = HabitDataManager.shared.getAllHabitIds()
        if !allIds.contains(habit.id) {
            allIds.append(habit.id)
            HabitDataManager.shared.saveAllHabitIds(allIds)
        }
        HabitDataManager.shared.updateWidgetTimeline()
    }

    private func syncAllHabitsToWidget() {
        // Sync all current habits to widget
        let allIds = habits.map { $0.id }
        HabitDataManager.shared.saveAllHabitIds(allIds)

        for habit in habits {
            let habitData = HabitData(from: habit)
            HabitDataManager.shared.saveHabitData(habitData)
        }

        HabitDataManager.shared.updateWidgetTimeline()
    }

    /// Ask about reminders once, after the first completion. The system
    /// permission dialog is only triggered if they tap REMIND ME, so a "not
    /// now" doesn't spend the single prompt iOS allows.
    private func considerReminderPrompt() {
        let completions = habits.reduce(0) { $0 + $1.completedDayKeys.count }
        let anyEnabled = habits.contains { $0.reminderEnabled }
        guard !hasAskedForReminders, !anyEnabled, completions == 1 else { return }

        Task {
            let status = await NotificationManager.shared.checkPermissionStatus()
            guard ReminderPrompt.shouldAsk(
                alreadyAsked: hasAskedForReminders,
                permission: status,
                anyReminderEnabled: anyEnabled,
                totalCompletions: completions
            ) else { return }
            // Let the day-one tile card land first
            try? await Task.sleep(nanoseconds: UInt64((TileCelebration.duration + 1.4) * 1_000_000_000))
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                showReminderPrompt = true
            }
        }
    }

    private func enableRemindersForAll(at time: Date) {
        hasAskedForReminders = true
        withAnimation(.easeOut(duration: 0.25)) { showReminderPrompt = false }

        Task {
            let granted = await NotificationManager.shared.requestPermission()
            guard granted else { return }
            let components = Calendar.current.dateComponents([.hour, .minute], from: time)
            for habit in habits {
                habit.reminderEnabled = true
                habit.reminderHour = components.hour ?? ReminderPrompt.defaultHour
                habit.reminderMinute = components.minute ?? ReminderPrompt.defaultMinute
            }
            try? modelContext.save()
            syncNotifications()
        }
    }

    /// Show a celebration inside the habit's tile, then clear it. Each tile
    /// keeps its own, so two habits finishing together both celebrate instead
    /// of queueing behind one full-screen card.
    private func showTileCelebration(_ event: CelebrationEvent, for habit: Habit) {
        guard let celebration = TileCelebration(event, completed: habit.completedDayKeys, todayKey: ContinuumDay.todayKey()) else { return }
        let habitId = habit.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            // Full-screen cards get this via CelebrationCard.start(); without
            // it the in-tile versions are felt-less copies of the same moment
            SoundManager.shared.triggerCelebrationHaptic()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                tileCelebrations[habitId] = celebration
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + TileCelebration.duration) {
                // Only clear our own: a newer celebration may have replaced it,
                // and a share tap may have cleared it already.
                guard tileCelebrations[habitId]?.id == celebration.id else { return }
                withAnimation(.easeOut(duration: 0.3)) {
                    tileCelebrations[habitId] = nil
                }
                if pendingReviewRequest {
                    pendingReviewRequest = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        requestReview()
                    }
                }
            }
        }
    }

    private func syncNotifications() {
        NotificationManager.shared.sync(habits: habits)
    }

    // MARK: - Data Integrity

    /// Update the app's own copy of the history, and offer back anything the
    /// store has lost. Not while iCloud may still be delivering it: that takes
    /// a finished import and 15 quiet seconds, or a minute without one.
    private func checkHistory() {
        lastImport = nil
        importWait = 0
        guard !checkingHistory else { return }
        checkingHistory = true
        Task { @MainActor in
            defer { checkingHistory = false }
            try? await Task.sleep(for: .seconds(6))
            while true {
                let missing = HistoryVault.shared.check(in: modelContext)
                guard !missing.isEmpty, !restoreOffered else { return }
                let delivered = lastImport.map { Date().timeIntervalSince($0) > 15 } ?? (importWait >= 60)
                if delivered && !isPresentingSomething {
                    restoreOffered = true
                    missingHistory = missing
                    offeringRestore = true
                }
                try? await Task.sleep(for: .seconds(5))
                importWait += 5
            }
        }
    }

    private func restoreMissingHistory() {
        // Looked up again: iCloud may have delivered some of it, or a removal,
        // while the question was on screen
        HistoryVault.shared.restore(HistoryVault.shared.check(in: modelContext), in: modelContext)
        missingHistory = []
        onboardingCompleted = true
        refreshOrder()
        refreshTrigger.toggle()
        syncAllHabitsToWidget()
        syncNotifications()
    }

    /// One-time (idempotent) migration of legacy midnight-local dates to
    /// canonical noon-UTC storage. Runs before anything reads streaks.
    private func migrateAllHabitDates() {
        var changed = CompletionLedger.repairDays(in: modelContext)
        for habit in allHabits {
            if habit.migrateToCanonicalStorage() { changed = true }
        }
        if changed { try? modelContext.save() }
    }

    /// CloudKit can't enforce unique IDs, so a habit edited on two devices
    /// before first sync can arrive twice. Merge duplicates (union of
    /// histories) and delete the extras — no completions are ever lost.
    private func dedupeHabits() {
        let grouped = Dictionary(grouping: allHabits, by: { $0.id })
        var changed = false

        for (_, group) in grouped where group.count > 1 {
            // Keep the one with the longest history; absorb the rest into it.
            // The ordering must be deterministic and based only on SYNCED
            // fields: if two devices dedupe concurrently and pick different
            // keepers, each deletes the other's — and the habit is lost
            // everywhere once the deletes sync. (Completion-count alone ties
            // in the common "both devices marked today" case, and Swift's
            // sort is not stable.)
            let sorted = group.sorted { a, b in
                if a.completedDatesArray.count != b.completedDatesArray.count {
                    return a.completedDatesArray.count > b.completedDatesArray.count
                }
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return (a.completedDayKeys.min() ?? 0) < (b.completedDayKeys.min() ?? 0)
            }
            let keeper = sorted[0]
            for duplicate in sorted.dropFirst() {
                keeper.absorb(duplicate)
                modelContext.delete(duplicate)
            }
            changed = true
        }

        if changed { try? modelContext.save() }
    }

    @discardableResult
    private func reconcileCompletions() -> Bool {
        CompletionLedger.reconcile(habits: allHabits, in: modelContext)
    }

    /// Apply completions/uncompletions made from the interactive widget.
    /// The widget already updated its own snapshot optimistically; here we
    /// bring SwiftData (the source of truth) up to date and fire milestones.
    private func applyPendingWidgetToggles() {
        let pending = HabitDataManager.shared.drainPendingToggles()
        guard !pending.isEmpty else { return }

        var touched = false
        var unapplied: [PendingHabitToggle] = []
        for toggle in pending {
            // A very old toggle must not override edits the user made since.
            guard Date().timeIntervalSince(toggle.timestamp) < 48 * 3600 else { continue }
            guard let habit = allHabits.first(where: { $0.id == toggle.habitId }) else {
                // On a cold launch the CloudKit-backed @Query can still be
                // empty — keep the toggle for the next activation instead of
                // silently discarding the user's completion.
                unapplied.append(toggle)
                continue
            }
            let dayKey = ContinuumDay.repaired(toggle.dayKey)
            let already = habit.completedDayKeys.contains(dayKey)
            guard already != toggle.completed else { continue }

            habit.setCompleted(toggle.completed, forDayKey: dayKey)
            touched = true
            if toggle.completed { UsageReporter.shared.note(.widgetMarked) }

            // Surface celebrations/graduation for today's completions
            if toggle.completed && dayKey == ContinuumDay.todayKey() {
                checkForMilestones(habit: habit, completed: true, dayKey: dayKey)
            }
        }

        if touched {
            try? modelContext.save()
        }
        HabitDataManager.shared.requeuePendingToggles(unapplied)
    }
}

#Preview {
    ContentView()
}

// MARK: - Toolbar

private extension ToolbarContent {
    /// iOS 26 wraps toolbar items in a Liquid Glass capsule; the icons read
    /// cleaner bare.
    @ToolbarContentBuilder
    func hidingSharedBackground() -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
