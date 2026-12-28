import Foundation

/// Calls back soon after a file has changed, and sometimes when it has not. Use it on the main queue only.
///
/// It looks at the path four times a second instead of keeping the file open, so replacing the file, or a folder above
/// it, needs no special care.
final class FileWatcher: ObservableObject {
    private var watch: Watch?

    deinit { stop() }

    /// `onChange` returns whether it could read the file. If not, it is called again.
    func start(url: URL, interval: TimeInterval = 0.25, onChange: @escaping () -> Bool) {
        stop()
        watch = Watch(url: url, interval: interval, onChange: onChange)
    }

    func stop() {
        watch?.stop()
        watch = nil
    }

    /// Looks at the file now.
    func check() { watch?.checkNow() }
}

/// One run of the watcher, from start to stop.
private final class Watch {
    private let url: URL
    private var onChange: (() -> Bool)?
    /// Looking at a file on a network volume that does not answer can block, so each watch has its own queue.
    private let queue = DispatchQueue(label: "FileWatcher")
    private let timer: DispatchSourceTimer
    // Only used on `queue`.
    private var rule = ReloadRule()
    private var isReloading = false

    init(url: URL, interval: TimeInterval, onChange: @escaping () -> Bool) {
        self.url = url
        self.onChange = onChange
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
    }

    func stop() {
        timer.cancel()
        onChange = nil
    }

    func checkNow() { queue.sync(execute: check) }

    private func check() {
        guard !isReloading else { return }
        let version = FileVersion(path: url.path)
        guard rule.shouldReload(version) else { return }
        isReloading = true
        DispatchQueue.main.async { [self] in
            // The file can be replaced by another one while it is read.
            let hasRead = onChange?() == true && FileVersion(path: url.path) == version
            queue.async { [self] in
                isReloading = false
                if hasRead { rule.didReload(version) }
            }
        }
    }
}

/// Tells one version of a file from another without reading it.
struct FileVersion: Equatable {
    let isEmpty: Bool
    /// Some volumes store times in whole seconds, so a quick second edit can look like the same version.
    let canMissEdits: Bool
    private let numbers: [Int]

    init(_ info: stat) {
        isEmpty = info.st_size == 0
        canMissEdits = info.st_mtimespec.tv_nsec == 0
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
        guard let version else {
            if wasEmpty { checksWithNews = 0 }
            return false
        }
        guard version != reloaded else {
            checksWithNews = 0
            checksWithoutNews += 1
            return version.canMissEdits && checksWithoutNews >= 10
        }
        // Saving often starts by emptying the file, so an empty one gets two seconds, and new text starts over.
        if version.isEmpty != wasEmpty { checksWithNews = 0 }
        wasEmpty = version.isEmpty
        checksWithNews += 1
        return version.isEmpty ? checksWithNews > 8 : isSettled || checksWithNews > 2
    }

    mutating func didReload(_ version: FileVersion?) {
        reloaded = version
        checksWithNews = 0
        checksWithoutNews = 0
    }
}
