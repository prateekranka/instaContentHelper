#if DEBUG
import Foundation

enum MiraClipFinderFixture {
    static func document(for date: Date) -> MiraDocument {
        let words = ["Start where you are.", "Keep a steady pace.", "Press the weight overhead.",
            "Breathe and reset.", "Finish the last round."]
        let purposes = ["Show your starting gear", "Show the pace", "Show the overhead press",
            "Show the reset", "Show the finish"]
        let idea = MiraIdea(title: "Clip finder Reel", hook: words[0], visual: "Film your workout",
            fit: "", filmingMinutes: 10, setup: "")
        let script = MiraScript(hook: words[0], spoken: words.joined(separator: " "), caption: "Move at your own pace.",
            durationSeconds: 28, language: "English")
        let shots = [3, 4, 10, 5, 6].enumerated().map { index, duration in
            MiraShot(purpose: purposes[index], editedSeconds: duration, recordingSeconds: duration,
                location: "Gym", props: "Workout gear", placement: "On a stand",
                framing: index == 2 ? "Full body" : "Close-up of workout gear",
                action: purposes[index], words: words[index], voiceover: false, onScreenText: "", simplerAlternative: "")
        }
        let board = MiraStoryboard(sourceScriptID: script.id, requirementsRevision: 0, shots: shots, mappings: [])
        var project = MiraProject()
        project.title = idea.title
        project.createdAt = date
        project.ideas = [idea]
        project.selectedIdeaID = idea.id
        project.scripts = [script]
        project.activeScriptID = script.id
        project.approvedScriptID = script.id
        project.storyboards = [board]
        project.activeStoryboardID = board.id
        project.startedFilming = true
        project.filmed = shots.map(\.id)
        project.isDemo = true
        var document = MiraDocument()
        document.projects = [project]
        return document
    }
}
#endif
