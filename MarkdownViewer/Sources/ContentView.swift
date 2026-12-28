import SwiftUI

struct ContentView: View {
    @ObservedObject var document: MarkdownDocument
    let fileURL: URL?

    @StateObject private var watcher: FileWatcher
    @State private var processEnds = ProcessEnds()
    var now: () -> ContinuousClock.Instant = { .now }

    /// Another one means a new web view: when the document moves to another folder, where its links and images start, and
    /// when WebKit's process for the page has ended, which leaves the web view empty.
    private struct PageID: Hashable {
        let folder: URL?
        let number: Int
    }

    private struct Shown: Equatable {
        let folder: URL?
        let text: String

        /// Strings are equal even if they spell é differently.
        static func == (old: Shown, new: Shown) -> Bool { old.folder == new.folder && old.text.hasSameScalars(as: new.text) }
    }

    init(document: MarkdownDocument, fileURL: URL?, watcher: @autoclosure @escaping () -> FileWatcher = FileWatcher()) {
        self.document = document
        self.fileURL = fileURL
        _watcher = StateObject(wrappedValue: watcher())
    }

    var body: some View {
        let folder = fileURL?.deletingLastPathComponent()
        WebView(markdown: document.text, baseDirectory: folder, processEnded: { processEnds.add(at: now()) })
            .id(PageID(folder: folder, number: processEnds.pages))
            .onChange(of: Shown(folder: folder, text: document.text)) { old, new in
                processEnds.startAgain(hasNewPage: old.folder != new.folder)
            }
            .frame(minWidth: 480, minHeight: 320)
            .navigationTitle(fileURL?.lastPathComponent ?? "Markdown")
            .onAppear { startWatching() }
            .onChange(of: fileURL) { _, _ in startWatching() }
            .onChange(of: ObjectIdentifier(document)) { _, _ in startWatching() }
            .onDisappear { watcher.stop() }
    }

    private func startWatching() {
        guard let url = fileURL else { return watcher.stop() }
        watcher.start(url: url, shown: document.text) { [document] in document.text = $0 }
    }
}

/// Counts how often the process has ended lately, because the document itself may be the cause.
struct ProcessEnds {
    private var recent: [ContinuousClock.Instant] = []
    private var hasGivenUp: Bool { recent.count > 3 }
    /// How many new pages were needed.
    private(set) var pages = 0

    mutating func add(at time: ContinuousClock.Instant) {
        guard !hasGivenUp else { return }
        recent = recent.filter { time - $0 < .seconds(60) } + [time]
        if !hasGivenUp { pages += 1 }
    }

    /// An edit may have removed the cause, and a move makes a new page anyway.
    mutating func startAgain(hasNewPage: Bool) {
        if hasGivenUp && !hasNewPage { pages += 1 }
        recent = []
    }
}
