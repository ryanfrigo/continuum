import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var allHabits: [Habit]
    @AppStorage(HabitSort.storageKey) private var habitSort: HabitSort = .manual

    private var habits: [Habit] { allHabits.filter { !$0.isArchived } }
    private var archivedHabits: [Habit] {
        allHabits.filter(\.isArchived).sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
    }

    @State private var isEditMode = false
    @State private var showingResetConfirmation = false
    @State private var showingAbout = false
    @State private var showingFeedback = false
    @State private var shareUsage = UsageReporter.enabled
    @State private var eveningActivity = EveningActivityManager.enabled
    @State private var notificationPermissionGranted = false
    @State private var showingPermissionAlert = false

    var body: some View {
        NavigationStack {
            List {
                // Preferences Section
                Section {
                    Toggle(isOn: Binding(
                        get: { SoundManager.soundEnabled },
                        set: { SoundManager.soundEnabled = $0 }
                    )) {
                        HStack {
                            Image(systemName: "speaker.wave.2.fill")
                                .foregroundStyle(HabitPalette.accent)
                            Text("Sound Effects")
                                .foregroundStyle(.white)
                        }
                    }
                    .tint(HabitPalette.accent)
                    .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))

                    Toggle(isOn: Binding(
                        get: { SoundManager.hapticsEnabled },
                        set: { SoundManager.hapticsEnabled = $0 }
                    )) {
                        HStack {
                            Image(systemName: "hand.tap.fill")
                                .foregroundStyle(HabitPalette.accent)
                            Text("Haptic Feedback")
                                .foregroundStyle(.white)
                        }
                    }
                    .tint(HabitPalette.accent)
                    .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))

                    Toggle(isOn: $shareUsage) {
                        HStack {
                            Image(systemName: "chart.bar.fill")
                                .foregroundStyle(HabitPalette.accent)
                            Text("Share Anonymous Usage")
                                .foregroundStyle(.white)
                        }
                    }
                    .tint(HabitPalette.accent)
                    .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))
                    .onChange(of: shareUsage) { _, on in UsageReporter.enabled = on }
                } header: {
                    Text("Preferences")
                        .foregroundStyle(.gray)
                } footer: {
                    Text("Tells us whether people get through setup and come back, plus a few daily counts like how many habits and how consistent. A random ID, never habit names or anything about you.")
                        .foregroundStyle(.gray.opacity(0.7))
                }

                // Notifications Section
                if !habits.isEmpty {
                    Section {
                        Picker(selection: $habitSort) {
                            ForEach(HabitSort.allCases) { sort in
                                Text(sort.label).tag(sort)
                            }
                        } label: {
                            HStack {
                                Image(systemName: "arrow.up.arrow.down")
                                    .foregroundStyle(HabitPalette.accent)
                                Text("Sort")
                                    .foregroundStyle(.white)
                            }
                        }
                        .tint(.gray)
                        .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))
                    } header: {
                        Text("Home Screen")
                            .foregroundStyle(.gray)
                    } footer: {
                        Text(habitSort == .manual
                             ? "Habits stay in the order below."
                             : "Habits re-sort as their consistency moves.")
                            .foregroundStyle(.gray.opacity(0.7))
                    }

                    Section {
                        ForEach(sortedHabits) { habit in
                            HabitNotificationRow(
                                habit: habit,
                                notificationPermissionGranted: notificationPermissionGranted,
                                onRequestPermission: { requestNotificationPermission(enabling: habit) },
                                onSave: { saveAndSchedule(habit) }
                            )
                            .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))
                        }
                    } header: {
                        Text("Reminders")
                            .foregroundStyle(.gray)
                    } footer: {
                        Text("Set a time and the days for each habit. You'll only get it if the habit isn't done yet, plus a nudge the evening after a miss. Never miss twice.")
                            .foregroundStyle(.gray.opacity(0.7))
                    }

                    if #available(iOS 26.0, *) {
                        Section {
                            Toggle("Open habits after 9 pm", isOn: $eveningActivity)
                                .tint(HabitPalette.accent)
                                .onChange(of: eveningActivity) { _, on in
                                    EveningActivityManager.enabled = on
                                    EveningActivityManager.shared.sync(habits: habits)
                                }
                                .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))
                        } header: {
                            Text("Lock Screen")
                                .foregroundStyle(.gray)
                        } footer: {
                            Text("From 9 pm, a Live Activity lists the habits not done yet today and stays until they are or the day ends. Habits marked from the widget clear it the next time you open the app.")
                                .foregroundStyle(.gray.opacity(0.7))
                        }
                    }

                    // Reorder Habits Section
                    if habitSort == .manual {
                        Section {
                            ForEach(sortedHabits) { habit in
                                HStack {
                                    Image(systemName: "line.3.horizontal")
                                        .foregroundStyle(.gray)
                                    Text(habit.name)
                                        .foregroundStyle(.white)
                                    Spacer()
                                    Text(habit.consistency.percent.map { "\($0)%" } ?? "new")
                                        .font(.caption)
                                        .foregroundStyle(HabitPalette.color(habit.colorProgress))
                                }
                                .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))
                            }
                            .onMove(perform: moveHabit)
                        } header: {
                            Text("Reorder Habits")
                                .foregroundStyle(.gray)
                        } footer: {
                            Text("Drag to reorder your habits on the home screen")
                                .foregroundStyle(.gray.opacity(0.7))
                        }
                    }
                }

                if !archivedHabits.isEmpty {
                    Section {
                        ForEach(archivedHabits) { habit in
                            HStack {
                                Text(habit.name)
                                    .foregroundStyle(.white.opacity(0.7))
                                Spacer()
                                Text("\(habit.daysDone) days")
                                    .font(.caption)
                                    .foregroundStyle(.gray)
                                Button("Restore") { restore(habit) }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(HabitPalette.accent)
                                    .buttonStyle(.borderless)
                                    .padding(.leading, 8)
                            }
                            .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))
                        }
                    } header: {
                        Text("Archived")
                            .foregroundStyle(.gray)
                    } footer: {
                        Text("Archived habits keep their history. They're off the home screen, the widget and reminders until you restore them.")
                            .foregroundStyle(.gray.opacity(0.7))
                    }
                }

                // App Info Section
                Section {
                    Button {
                        UserDefaults.standard.set(false, forKey: "hasCompletedWalkthrough")
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: "questionmark.circle")
                                .foregroundStyle(HabitPalette.accent)
                            Text("Show Walkthrough")
                                .foregroundStyle(.white)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.gray)
                        }
                    }
                    .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))

                    Button {
                        showingFeedback = true
                    } label: {
                        HStack {
                            Image(systemName: "bubble.left.fill")
                                .foregroundStyle(HabitPalette.accent)
                            Text("Send Feedback")
                                .foregroundStyle(.white)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.gray)
                        }
                    }
                    .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))

                    Button {
                        showingAbout = true
                    } label: {
                        HStack {
                            Image(systemName: "info.circle")
                                .foregroundStyle(HabitPalette.accent)
                            Text("About Continuum")
                                .foregroundStyle(.white)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.gray)
                        }
                    }
                    .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))

                    HStack {
                        Image(systemName: "diamond.fill")
                            .foregroundStyle(HabitPalette.accent)
                        Text("VERSION")
                            .font(.subheadline.monospaced())
                            .foregroundStyle(.white)
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.0")
                            .font(.subheadline.monospaced())
                            .foregroundStyle(HabitPalette.accent)
                    }
                    .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))
                } header: {
                    Text("App")
                        .foregroundStyle(.gray)
                }

                // Danger Zone
                Section {
                    Button(role: .destructive) {
                        showingResetConfirmation = true
                    } label: {
                        HStack {
                            Image(systemName: "trash")
                            Text("Delete All Habits")
                        }
                        .foregroundStyle(.red)
                    }
                    .listRowBackground(Color(red: 0.1, green: 0.1, blue: 0.11))
                } header: {
                    Text("Danger Zone")
                        .foregroundStyle(.gray)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // UIKit draws the navigation title, out of the app font's reach
                ToolbarItem(placement: .principal) {
                    Text("SETTINGS")
                        .font(.caption.weight(.bold).monospaced())
                        .foregroundStyle(.white.opacity(0.4))
                        .tracking(2)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("DONE") {
                        dismiss()
                    }
                    .font(.caption.weight(.semibold).monospaced())
                    .foregroundStyle(HabitPalette.accent)
                }
            }
            .onAppear {
                checkNotificationPermission()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                checkNotificationPermission()
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingFeedback) {
            FeedbackSheet(kind: .settings)
        }
        .confirmationDialog("Delete All Habits?", isPresented: $showingResetConfirmation, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) {
                deleteAllHabits()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will permanently delete all your habits and their history. This cannot be undone.")
        }
        .sheet(isPresented: $showingAbout) {
            AboutView()
        }
        .alert("Notifications Disabled", isPresented: $showingPermissionAlert) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Please enable notifications in Settings to receive habit reminders.")
        }
    }

    private var sortedHabits: [Habit] {
        habits.sorted { ($0.order ?? 0) < ($1.order ?? 0) }
    }

    private func moveHabit(from source: IndexSet, to destination: Int) {
        var reorderedHabits = sortedHabits
        reorderedHabits.move(fromOffsets: source, toOffset: destination)

        for (index, habit) in reorderedHabits.enumerated() {
            habit.order = index
        }

        try? modelContext.save()
    }

    private func restore(_ habit: Habit) {
        habit.archivedAt = nil
        habit.order = (habits.map { $0.order ?? 0 }.max() ?? -1) + 1
        try? modelContext.save()
    }

    private func deleteAllHabits() {
        // Read before the delete: a deleted habit's fields may be gone
        let ids = Set(allHabits.map(\.id))
        NotificationManager.shared.sync(habits: [])
        CompletionLedger.deleteMarks(for: ids, in: modelContext)
        HistoryVault.shared.forgetAll()
        for habit in allHabits {
            modelContext.delete(habit)
        }
        try? modelContext.save()
        // Clean up widget data
        for id in ids { HabitDataManager.shared.removeHabitData(for: id) }
        HabitDataManager.shared.saveAllHabitIds([])
        HabitDataManager.shared.updateWidgetTimeline()
        dismiss()
    }

    private func checkNotificationPermission() {
        Task {
            let status = await NotificationManager.shared.checkPermissionStatus()
            await MainActor.run {
                notificationPermissionGranted = (status == .authorized)
            }
        }
    }

    /// The user flipped a reminder on before granting permission — finish
    /// what they asked for once they allow it, instead of making them tap twice.
    private func requestNotificationPermission(enabling habit: Habit) {
        Task {
            let granted = await NotificationManager.shared.requestPermission()
            await MainActor.run {
                notificationPermissionGranted = granted
                if granted {
                    habit.reminderEnabled = true
                    saveAndSchedule(habit)
                } else {
                    showingPermissionAlert = true
                }
            }
        }
    }

    private func saveAndSchedule(_ habit: Habit) {
        try? modelContext.save()
        NotificationManager.shared.sync(habits: habits)
    }
}

// MARK: - Habit Notification Row

struct HabitNotificationRow: View {
    @Bindable var habit: Habit
    let notificationPermissionGranted: Bool
    let onRequestPermission: () -> Void
    let onSave: () -> Void

    @State private var showTimePicker = false
    @State private var days: Set<Int> = ReminderDays.everyDay

    /// Weekdays in the user's order (Monday first where that's the custom).
    private var weekdayOrder: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Habit name and toggle
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(habit.name)
                        .font(.headline)
                        .foregroundStyle(.white)

                    if habit.reminderEnabled {
                        Text(days == ReminderDays.everyDay ? formattedTime : "\(formattedTime) · \(daysSummary)")
                            .font(.caption)
                            .foregroundStyle(HabitPalette.accent)
                    }
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { habit.reminderEnabled },
                    set: { newValue in
                        if newValue && !notificationPermissionGranted {
                            onRequestPermission()
                        } else {
                            habit.reminderEnabled = newValue
                            onSave()
                        }
                    }
                ))
                .tint(HabitPalette.accent)
                .labelsHidden()
            }

            // Time picker (shown when enabled)
            if habit.reminderEnabled {
                HStack {
                    Image(systemName: "bell.fill")
                        .foregroundStyle(HabitPalette.accent)
                        .font(.caption)

                    Text("Remind at")
                        .font(.subheadline)
                        .foregroundStyle(.gray)

                    Spacer()

                    DatePicker(
                        "",
                        selection: Binding(
                            get: { habit.reminderTime },
                            set: { newValue in
                                habit.reminderTime = newValue
                                onSave()
                            }
                        ),
                        displayedComponents: .hourAndMinute
                    )
                    .labelsHidden()
                    .tint(HabitPalette.accent)
                    .colorScheme(.dark)
                }
                .padding(.top, 4)

                // Which days it fires. At least one stays on.
                HStack(spacing: 6) {
                    ForEach(weekdayOrder, id: \.self) { day in
                        let on = days.contains(day)
                        Button {
                            var next = days
                            if on { next.remove(day) } else { next.insert(day) }
                            guard !next.isEmpty else { return }
                            days = next
                            ReminderDays.set(next, for: habit.id)
                            onSave()
                        } label: {
                            Text(Calendar.current.veryShortWeekdaySymbols[day - 1])
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(on ? Color.black : Color.white.opacity(0.5))
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(on ? HabitPalette.accent : Color.white.opacity(0.08))
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                        .accessibilityValue(on ? "Reminder on" : "Reminder off")
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .onAppear { days = ReminderDays.days(for: habit.id) }
    }

    private var daysSummary: String {
        weekdayOrder.filter(days.contains)
            .map { Calendar.current.shortWeekdaySymbols[$0 - 1] }
            .joined(separator: " ")
    }

    private var formattedTime: String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: habit.reminderTime)
    }
}

// MARK: - About View

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var ringRotation: Double = 0
    @State private var glowPulse: Double = 0.3
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                // Subtle grid background
                GridPattern()
                    .opacity(0.03)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 32) {
                        // Geometric Logo
                        ZStack {
                            // Outer rotating ring
                            Circle()
                                .stroke(HabitPalette.accent.opacity(0.2), lineWidth: 1)
                                .frame(width: 140, height: 140)

                            // Dashed rotating ring
                            Circle()
                                .stroke(HabitPalette.accent.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 8]))
                                .frame(width: 120, height: 120)
                                .rotationEffect(.degrees(ringRotation))

                            // Inner ring with glow
                            Circle()
                                .stroke(HabitPalette.accent, lineWidth: 2)
                                .frame(width: 90, height: 90)
                                .shadow(color: HabitPalette.accent.opacity(glowPulse), radius: 15)

                            // Center mark: the app icon, a grid lit coral to blue
                            // with one missed day. The old infinity sign meant
                            // "forever", the streak idea.
                            VStack(spacing: 3) {
                                ForEach(0..<4, id: \.self) { row in
                                    HStack(spacing: 3) {
                                        ForEach(0..<4, id: \.self) { col in
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(row == 1 && col == 2
                                                      ? Color.white.opacity(0.12)
                                                      : HabitPalette.color(Double(row + col) / 6))
                                                .frame(width: 9, height: 9)
                                        }
                                    }
                                }
                            }

                            // Corner brackets
                            ForEach(0..<4, id: \.self) { i in
                                CornerBracket()
                                    .stroke(HabitPalette.accent.opacity(0.6), lineWidth: 1)
                                    .frame(width: 16, height: 16)
                                    .rotationEffect(.degrees(Double(i) * 90))
                                    .offset(
                                        x: (i == 0 || i == 3) ? -60 : 60,
                                        y: (i == 0 || i == 1) ? -60 : 60
                                    )
                            }
                        }
                        .padding(.top, 30)

                        VStack(spacing: 12) {
                            Text("continuum")
                                .font(.title2.weight(.bold).monospaced())
                                .foregroundStyle(.white)
                                .tracking(6)

                            Text("CONSISTENCY TRACKER")
                                .font(.caption.monospaced())
                                .foregroundStyle(HabitPalette.accent)
                                .tracking(2)

                            Rectangle()
                                .fill(HabitPalette.accent.opacity(0.3))
                                .frame(width: 60, height: 1)
                                .padding(.vertical, 4)

                            Text("VERSION \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.gray)
                                .tracking(2)
                        }

                        // Info Cards
                        VStack(spacing: 16) {
                            AboutCard(
                                icon: "percent",
                                code: "SYS.CONSISTENCY",
                                title: "CONSISTENCY",
                                description: "Share of the last 4 weeks you showed up, counted from your first day done. A miss dents it. Nothing resets it."
                            )

                            AboutCard(
                                icon: "waveform.path.ecg",
                                code: "SYS.STRONG.080",
                                title: "WHY 80%",
                                description: "Lally et al. (2010): daily habits took a median of 66 days to become automatic, 18 to 254 across people, and one missed day didn't materially slow it down. Nobody can tell you the day it clicks, so we track what you control: 80% over the last four weeks is strong. The 80% is our line, not the studies'."
                            )

                            AboutCard(
                                icon: "diamond.fill",
                                code: "SYS.MILESTONES",
                                title: "MILESTONES",
                                description: "A small card at 1, 3, 5, 7, 21, 100 and 365 days done. It's a running total, so a missed day never takes one away."
                            )
                        }
                        .padding(.horizontal)

                        Spacer(minLength: 40)

                        VStack(spacing: 4) {
                            Text("DEVELOPED BY")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.gray.opacity(0.5))
                                .tracking(2)
                            Text("ORION LABS")
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(.gray)
                                .tracking(3)
                        }
                        .padding(.bottom, 20)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("DONE") {
                        dismiss()
                    }
                    .font(.caption.weight(.semibold).monospaced())
                    .foregroundStyle(HabitPalette.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 20).repeatForever(autoreverses: false)) {
                ringRotation = 360
            }
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                glowPulse = 0.8
            }
        }
    }
}

struct AboutCard: View {
    let icon: String
    let code: String
    let title: String
    let description: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(HabitPalette.accent)

                Spacer()

                Text(code)
                    .font(.caption2.monospaced())
                    .foregroundStyle(HabitPalette.accent.opacity(0.6))
            }

            Text(title)
                .font(.subheadline.weight(.bold).monospaced())
                .foregroundStyle(.white)
                .tracking(1)

            Text(description)
                .font(.caption)
                .foregroundStyle(.gray)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.06, green: 0.06, blue: 0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.gray.opacity(0.15), lineWidth: 1)
        )
    }
}

#Preview {
    SettingsView()
}
