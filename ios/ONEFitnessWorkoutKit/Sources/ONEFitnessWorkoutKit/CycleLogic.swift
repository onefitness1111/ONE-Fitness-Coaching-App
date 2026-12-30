import Foundation

/// Matches the iPhone `getCurrentCycleCompletedDays` and next-day selection.
/// A day counts only when the saved log has completed work. Suggested days
/// can show as done but do not gate the cycle. Only an active program is used.
public enum CycleLogic {
    public static func workoutLogHasCompletedWork(_ log: WorkoutLogEntry) -> Bool {
        WorkoutRules.workoutLogHasCompletedWork(log)
    }

    public static func currentCycleCompletedDays(
        logs: [WorkoutLogEntry],
        programDays: [ProgramDay]
    ) -> Set<String> {
        let dayIds = programDays.map(\.id)
        if dayIds.isEmpty { return [] }
        let dayIdSet = Set(dayIds)
        let gateIds = Set(programDays.filter { !$0.suggested }.map(\.id))
        let effectiveGate = gateIds.isEmpty ? dayIdSet : gateIds

        let sessions = logs
            .filter { dayIdSet.contains($0.dayId) && workoutLogHasCompletedWork($0) }
            .map { (dayId: $0.dayId, sortKey: $0.loggedAt ?? $0.date) }
            .sorted { $0.sortKey < $1.sortKey }

        var completed = Set<String>()
        for session in sessions {
            completed.insert(session.dayId)
            if effectiveGate.isSubset(of: completed) {
                completed.removeAll()
            }
        }
        return completed
    }

    public static func activeProgram(in programs: [SavedProgram]) -> SavedProgram? {
        programs.first { $0.status == "active" }
    }

    /// Next committed day in the current cycle. Optional days stay available
    /// from Choose Day and are never auto-started ahead of a committed day.
    public static func nextCommittedDay(program: SavedProgram, logs: [WorkoutLogEntry]) -> ProgramDay? {
        guard program.status == "active" else { return nil }
        let committed = program.programDays.filter { !$0.suggested }
        let done = currentCycleCompletedDays(logs: logs, programDays: program.programDays)
        return committed.first { !done.contains($0.id) } ?? committed.first
    }

    public static func choosableDays(program: SavedProgram) -> [ProgramDay] {
        guard program.status == "active" else { return [] }
        let committed = program.programDays.filter { !$0.suggested }
        let counted = program.programDays.filter { $0.suggested && $0.countsTowardFive }
        let extras = program.programDays.filter { $0.suggested && !$0.countsTowardFive }
        return committed + counted + extras
    }
}
