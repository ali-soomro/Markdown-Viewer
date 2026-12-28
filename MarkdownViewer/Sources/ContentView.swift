import SwiftUI

struct ContentView: View {
    @ObservedObject var document: MarkdownDocument
    let fileURL: URL?

    @StateObject private var watcher = FileWatcher()

    var body: some View {
        WebView(markdown: document.text, baseDirectory: fileURL?.deletingLastPathComponent())
            .frame(minWidth: 480, minHeight: 320)
            .navigationTitle(fileURL?.lastPathComponent ?? "Markdown")
            .onAppear { startWatching() }
            .onChange(of: fileURL) { _, _ in startWatching() }
            .onChange(of: ObjectIdentifier(document)) { _, _ in startWatching() }
            .onDisappear { watcher.stop() }
    }

    private func startWatching() {
        guard let url = fileURL else { return watcher.stop() }
        watcher.start(url: url) { data in
            document.reload(from: data)
        }
    }
}
