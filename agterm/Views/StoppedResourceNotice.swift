import agtermCore
import SwiftUI

/// What the terminal area says for a page or terminal app that does not run.
struct StoppedResourceNotice: View {
    let session: Session
    let store: AppStore
    let chromeText: Color

    var body: some View {
        VStack(spacing: 12) {
            Text(text).foregroundStyle(chromeText.opacity(0.66))
            Button("Start") { store.startResource(session.id) }
                .accessibilityIdentifier("resource-start")
        }
        .terminalColorScheme()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("resource-stopped")
    }

    private var text: String {
        switch session.resource?.stopped {
        case .idle: "Stopped: not used for \(ResourceForm.duration(session.resource?.rule.idleMinutes ?? ResourceRule.defaultIdleMinutes))"
        case .user: "Stopped"
        case .ended: "The program has ended"
        case .waiting, nil: "Not running"
        }
    }
}
