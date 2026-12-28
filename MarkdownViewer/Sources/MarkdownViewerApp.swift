import SwiftUI

@main
struct MarkdownViewerApp: App {
    /// This comes before macOS reopens any document.
    init() { NSDocument.refuseEverySave() }

    var body: some Scene {
        DocumentGroup(viewing: MarkdownDocument.self) { file in
            ContentView(document: file.document, fileURL: file.fileURL)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
