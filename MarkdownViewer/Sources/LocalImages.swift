import UniformTypeIdentifiers
import WebKit

/// Reads local images for the page, because WebKit does not let the page read files. Their addresses have a scheme that
/// the content security policy only allows for images, and after the "?" a path that starts at the document's folder, or a
/// whole address. After another "?" is what the document has there, which does not matter for finding the file.
final class LocalImages: NSObject, WKURLSchemeHandler {
    static let scheme = "local-image"
    private let folder: URL
    private(set) var running: Set<ObjectIdentifier> = []
    private var isStopped = false
    /// Does not wait, even for a pipe. Tests write down what is opened.
    var openFile: (String) -> Int32 = { Darwin.open($0, O_RDONLY | O_NONBLOCK) }
    var readPart: (FileHandle, Int) throws -> Data? = { try $0.read(upToCount: $1) }

    /// Relative addresses start at the folder.
    init(folder: URL) { self.folder = folder }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let address = task.request.url else { return }
        guard !isStopped else { return task.didFailWithError(URLError(.cannotOpenFile)) } // WebKit tells the page nothing about .cancelled.
        running.insert(ObjectIdentifier(task))
        DispatchQueue.global(qos: .userInitiated).async { self.answer(task, for: address) }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        running.remove(ObjectIdentifier(task))
    }

    /// WebKit does not do it when a page is replaced or closed.
    func stopAll() { (running, isStopped) = ([], true) }

    private func answer(_ task: WKURLSchemeTask, for address: URL) {
        guard ifRunning(task, {}) else { return } // Do not even open the file for a request that was stopped before.
        do {
            guard let (file, type, size) = open(address) else { throw URLError(.cannotOpenFile) }
            let response = URLResponse(url: address, mimeType: type.preferredMIMEType, expectedContentLength: -1, textEncodingName: nil)
            guard ifRunning(task, { task.didReceive(response) }) else { return }
            var rest = size // A file that keeps growing would never end.
            while rest > 0, let part = try readPart(file, min(rest, 1_000_000)), !part.isEmpty {
                guard ifRunning(task, { task.didReceive(part) }) else { return }
                rest -= part.count
            }
            ifRunning(task) { task.didFinish(); running.remove(ObjectIdentifier(task)) }
        } catch {
            ifRunning(task) { task.didFailWithError(error); running.remove(ObjectIdentifier(task)) }
        }
    }

    /// WebKit raises an exception if a task gets an answer after it was stopped.
    @discardableResult
    private func ifRunning(_ task: WKURLSchemeTask, _ answer: () -> Void) -> Bool {
        DispatchQueue.main.sync {
            guard running.contains(ObjectIdentifier(task)) else { return false }
            answer()
            return true
        }
    }

    /// Opens only regular files whose name is that of an image or a PDF, which WebKit shows as an image too.
    func open(_ address: URL) -> (file: FileHandle, type: UTType, size: Int)? {
        guard let text = address.query(percentEncoded: true)?.prefix(while: { $0 != "?" }).removingPercentEncoding,
              let link = URL(string: text, relativeTo: folder)?.absoluteURL, isOnThisComputer(link), !isFileReference(text),
              let type = UTType(filenameExtension: link.pathExtension), type.conforms(to: .image) || type == .pdf else { return nil }
        // Opening alone can already disturb a device or a pipe, so look first. Then look again, as it may have been replaced.
        var info = stat()
        guard stat(link.path, &info) == 0, isRegularFile(info) else { return nil }
        let descriptor = openFile(link.path)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard fstat(descriptor, &info) == 0, isRegularFile(info) else { return nil }
        return (file, type, Int(info.st_size))
    }

    private func isOnThisComputer(_ link: URL) -> Bool {
        let host = (link.host() ?? "").removingPercentEncoding?.lowercased() // nil if it is not valid
        return link.scheme?.lowercased() == "file" && link.user() == nil && link.port == nil && (host == "" || host == "localhost")
            && link.path.hasPrefix("/")
    }

    /// URL turns a file reference into the path of its file, where another one can be by the time it is opened.
    private func isFileReference(_ text: String) -> Bool {
        guard let link = CFURLCreateWithString(nil, text as CFString, folder as CFURL) else { return true } // WebKit's are valid.
        return CFURLIsFileReferenceURL(CFURLCopyAbsoluteURL(link))
    }

    private func isRegularFile(_ info: stat) -> Bool { info.st_mode & S_IFMT == S_IFREG }
}
