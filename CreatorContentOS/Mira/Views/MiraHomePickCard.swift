import SwiftUI

struct MiraHomePickCard: View {
    let state: MiraPickState
    let onMake: () -> Void
    let onAnother: () -> Void

    var body: some View {
        MiraFeedCard {
            switch state {
            case .idle:
                EmptyView()
            case .working(_, _, let previous, let step):
                if let previous { idea(previous) }
                ProgressView(progressText(step))
                    .accessibilityIdentifier("mira.pick.wait")
            case .ready(_, let job, _):
                if let output = job.output {
                    idea(output)
                    if let board = output.storyboard {
                        let pictures = state.pictures
                        MiraGhostReelPreview(
                            reel: MiraGhostReel(board: board, hook: output.script?.hook ?? "",
                                                picture: { pictures[$0] }), placement: .home)
                            .id(board.id)
                    }
                }
                VStack(spacing: 8) {
                    Button(state.nextAction.title, action: onMake)
                        .buttonStyle(MiraPrimaryStyle())
                        .accessibilityIdentifier("mira.pick.make")
                    Button("Try another idea", action: onAnother)
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("mira.pick.another")
                }
            case .failed(_, _, let previous, let message):
                if let previous { idea(previous) }
                Text(message).accessibilityIdentifier("mira.pick.error")
                Button(state.nextAction.title, action: onAnother)
                    .buttonStyle(MiraPrimaryStyle())
                    .accessibilityIdentifier("mira.pick.retry")
            }
        }
    }

    @ViewBuilder private func idea(_ output: MiraOutput) -> some View {
        if let reason = output.reason, let idea = output.ideas?.first {
            MiraSectionTitle(text: "My pick for you")
            Text(reason).accessibilityIdentifier("mira.pick.reason")
            Text(idea.title).font(.title2.bold()).accessibilityIdentifier("mira.pick.title")
            Text(idea.visual)
        }
    }

    private func progressText(_ step: MiraGenerationStep?) -> String {
        switch step {
        case nil: "Finding one idea for you"
        case .ideaReady: "Writing your words"
        case .scriptReady: "Planning your shots"
        case .storyboardReady: "Finishing your pick"
        }
    }
}
