//
//  Settings.swift
//  TaskTool
//
//  Created by Mikkel Lund Lindemark on 27/01/2026.
//

import Foundation

struct Habit: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var completedDates: [String] // Day keys formatted yyyy-MM-dd

    init(id: String = UUID().uuidString, name: String, completedDates: [String] = []) {
        self.id = id
        self.name = name
        self.completedDates = completedDates
    }
}

struct OverviewReminder: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var date: String? // Optional target/milestone day key formatted yyyy-MM-dd
    var notes: String

    init(
        id: String = UUID().uuidString,
        title: String,
        date: String? = nil,
        notes: String = ""
    ) {
        self.id = id
        self.title = title
        self.date = date
        self.notes = notes
    }
}

struct Settings: Codable, Equatable {
    var planOrder: [String] // Array of plan names in display order
    var availableTags: [String] // Global registry of tags, reusable across all tasks
    var availableStakeholders: [String] // Global directory of stakeholders/people
    var overviewSelectedPlanNames: [String]?
    var overviewFocusDate: String?
    var overviewFocusNote: String
    var overviewFocusTaskIDs: [String]
    var habits: [Habit]
    var overviewReminders: [OverviewReminder]

    init(
        planOrder: [String] = [],
        availableTags: [String] = [],
        availableStakeholders: [String] = [],
        overviewSelectedPlanNames: [String]? = nil,
        overviewFocusDate: String? = nil,
        overviewFocusNote: String = "",
        overviewFocusTaskIDs: [String] = [],
        habits: [Habit] = [],
        overviewReminders: [OverviewReminder] = []
    ) {
        self.planOrder = planOrder
        self.availableTags = availableTags
        self.availableStakeholders = availableStakeholders
        self.overviewSelectedPlanNames = overviewSelectedPlanNames
        self.overviewFocusDate = overviewFocusDate
        self.overviewFocusNote = overviewFocusNote
        self.overviewFocusTaskIDs = overviewFocusTaskIDs
        self.habits = habits
        self.overviewReminders = overviewReminders
    }
}
