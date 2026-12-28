import SwiftUI

struct ContentView: View {
    @ObservedObject var document: MarkdownDocument
    let fileURL: URL?

    @StateObject private var watcher: FileWatcher
    @StateObject private var recovery: PageRecovery

    /// Another one means a new web view: when the document moves to another folder, where its links and images start, and
    /// when WebKit's process for the page has ended, which leaves the web view empty.
    private struct PageID: Hashable {
        let folder: URL?
        let number: Int
    }

    init(document: MarkdownDocument, fileURL: URL?, watcher: @autoclosure @escaping () -> FileWatcher = FileWatcher(),
         recovery: @autoclosure @escaping () -> PageRecovery = PageRecovery()) {
        self.document = document
        self.fileURL = fileURL
        _watcher = StateObject(wrappedValue: watcher())
        _recovery = StateObject(wrappedValue: recovery())
    }

    var body: some View {
        let folder = fileURL?.deletingLastPathComponent()
        WebView(markdown: document.text, baseDirectory: folder, recovery: recovery)
            .id(PageID(folder: folder, number: recovery.pages))
            .onReceive(document.$text) { recovery.show($0) } // at once, unlike onChange
            .onChange(of: folder) { recovery.startAgain() }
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

/// Asks for a new page when WebKit's process for the page has ended, but not if that happens again and again, because the
/// document itself may be the cause. Pages hold on to this, so it knows nothing of the view.
class PageRecovery: ObservableObject {
    /// How many new pages were needed.
    @Published private(set) var pages = 0
    /// SwiftUI makes a new page before it lets go of the old one, whose process does not matter any more.
    weak var newestPage: WebView.Coordinator?
    private(set) var text: String?
    private var recentEnds: [ContinuousClock.Instant] = []
    private var hasGivenUp: Bool { recentEnds.count > 3 }
    private let now: () -> ContinuousClock.Instant

    init(now: @escaping () -> ContinuousClock.Instant = { .now }) { self.now = now }

    func processEnded(of page: WebView.Coordinator) {
        guard page === newestPage, !hasGivenUp else { return }
        let time = now()
        recentEnds = recentEnds.filter { time - $0 < .seconds(60) } + [time]
        if !hasGivenUp { pages += 1 }
    }

    /// Another text may not have the cause any more.
    func show(_ new: String) {
        if let text, text.hasSameScalars(as: new) { return }
        if hasGivenUp { pages += 1 }
        text = new
        startAgain()
    }

    /// A move is enough for this, because it makes a new page anyway.
    func startAgain() { recentEnds = [] }
}
