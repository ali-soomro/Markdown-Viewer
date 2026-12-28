import Foundation

/// Calls back soon after a file has changed, and sometimes when it has not. Use it on the main queue only.
///
/// It looks at the path four times a second instead of keeping the file open, so replacing the file, or a folder above
/// it, needs no special care.
final class FileWatcher: ObservableObject {
    private(set) var timer: DispatchSourceTimer?

    deinit { stop() }

    /// `onChange` returns whether it could read the file. If not, it is called again.
    func start(url: URL, onChange: @escaping () -> Bool) {
        stop()
        // Looking at a file on a network volume that does not answer can block, so each watch has its own queue.
        let queue = DispatchQueue(label: "FileWatcher")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        var rule = ReloadRule()
        var isReloading = false
        timer.schedule(deadline: .now(), repeating: 0.25)
        timer.setEventHandler { [weak timer] in
            guard !isReloading else { return }
            let version = FileVersion(path: url.path)
            guard rule.shouldReload(version) else { return }
            isReloading = true
            DispatchQueue.main.async {
                let hasRead = timer?.isCancelled == false && onChange()
                queue.async {
                    isReloading = false
                    if hasRead { rule.didReload(version) }
                }
            }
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
    private var wasEmpty = false
    private var checksWithNews = 0
    private var checksWithoutNews = 0

    /// The version is nil if there is no file.
    mutating func shouldReload(_ version: FileVersion?) -> Bool {
        let isSettled = version == last
        last = version
        guard let version else { return false }
        guard version != reloaded else {
            // Some volumes store times in whole seconds, so a quick second edit can look like the same version.
            checksWithNews = 0
            checksWithoutNews += 1
            return checksWithoutNews == 10
        }
        // Saving often starts by emptying the file, so an empty one gets two seconds, and new text starts over.
        if version.isEmpty != wasEmpty { checksWithNews = 0 }
        wasEmpty = version.isEmpty
        checksWithNews += 1
        return version.isEmpty ? checksWithNews > 8 : isSettled || checksWithNews > 2
    }

    mutating func didReload(_ version: FileVersion?) {
        if version != reloaded { checksWithoutNews = 0 }
        reloaded = version
        checksWithNews = 0
    }
}
