import Foundation

/// Calls back soon after a file has changed, and sometimes when it has not. Use it on the main queue only.
///
/// It looks at the path four times a second instead of keeping the file open, so replacing the file, or a folder above
/// it, needs no special care.
final class FileWatcher: ObservableObject {
    private var timer: DispatchSourceTimer?

    deinit { stop() }

    func start(url: URL, onChange: @escaping () -> Void) {
        stop()
        // Looking at a file on a network volume that does not answer can block, so each watch has its own queue.
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "FileWatcher"))
        var rule = ReloadRule()
        timer.schedule(deadline: .now(), repeating: 0.25)
        timer.setEventHandler { [weak timer] in
            guard rule.shouldReload(FileVersion(path: url.path)) else { return }
            DispatchQueue.main.async { if timer?.isCancelled == false { onChange() } }
        }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}

/// Tells one version of a file from another without reading it.
struct FileVersion: Equatable {
    let isEmpty: Bool
    private let numbers: [Int]

    init(_ info: stat) {
        isEmpty = info.st_size == 0
        numbers = [Int(info.st_dev), Int(truncatingIfNeeded: info.st_ino), Int(info.st_size),
                   info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec, info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
    }

    /// Nil if there is no file.
    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        self.init(info)
    }
}

/// Decides after each check whether to reload.
struct ReloadRule {
    private var reloaded: FileVersion?
    private var last: FileVersion?
    private var checksWithNews = 0
    private var checksSinceReload = 0

    mutating func shouldReload(_ version: FileVersion?) -> Bool {
        // Saving often starts by emptying the file, so an empty one gets two seconds, and new text starts over.
        if version == nil || version?.isEmpty != last?.isEmpty { checksWithNews = 0 }
        let isSettled = version == last
        last = version
        checksSinceReload += 1
        guard let version, version != reloaded else {
            // Some volumes store times in whole seconds, so a quick second edit can look like the same version.
            return version != nil && checksSinceReload == 10
        }
        checksWithNews += 1
        guard version.isEmpty ? checksWithNews > 8 : isSettled || checksWithNews > 2 else { return false }
        reloaded = version
        checksWithNews = 0
        checksSinceReload = 0
        return true
    }
}
