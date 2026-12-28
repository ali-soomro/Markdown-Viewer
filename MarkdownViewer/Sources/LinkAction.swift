import Foundation

/// What a click on a link does. Documents can come from anyone, so a click must not run anything.
enum LinkAction: Equatable {
    /// Web and mail addresses open in the default app for them.
    case openOutside(URL)
    /// Files of a type this app reads open in this app.
    case openHere(URL)
    /// Other files and folders are only shown in Finder.
    case showInFinder(URL)
    case refuse

    init(for link: URL) {
        switch link.scheme?.lowercased() {
        case "http", "https", "mailto": self = .openOutside(link)
        case "file": self.init(forFile: link)
        default: self = .refuse
        }
    }

    private init(forFile link: URL) {
        let path = link.path
        // With a host after the slashes, the path is usually not one on this Mac.
        guard (link.host ?? "").isEmpty, link.port == nil, link.user == nil, path.hasPrefix("/"),
              FileManager.default.fileExists(atPath: path) else {
            self = .refuse
            return
        }
        // Judge the file that a symbolic link leads to, not the name of the link.
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let type = try? file.resourceValues(forKeys: [.contentTypeKey]).contentType
        let isReadable = type.map(MarkdownDocument.readableContentTypes.contains) ?? false
        self = isReadable ? .openHere(file) : .showInFinder(file)
    }
}
