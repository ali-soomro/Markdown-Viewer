import Foundation

/// Reports the text of a file soon after it has changed. Use it on the main queue only.
///
/// It looks at the path four times a second instead of keeping the file open, so replacing the file, or a folder above
/// it, needs no special care.
final class FileWatcher: ObservableObject {
    /// Tests replace these to notice a step, or to change the file at a certain moment.
    struct Steps {
        var look: (String) -> FileVersion? = { FileVersion(path: $0) }
        var open: (String) -> OpenFile? = { OpenFile(path: $0) }
        var decode: (Data) -> String = TextDecoder.decode
        var isSame: (String, String) -> Bool = { $0.hasSameScalars(as: $1) }
    }

    var steps = Steps()
    private(set) var watch: Watch?

    deinit { stop() }

    /// The text that is `shown` already is not reported.
    func start(url: URL, shown: String? = nil, interval: TimeInterval = 0.25, onChange: @escaping (String) -> Void) {
        stop()
        watch = Watch(url: url, shown: shown, steps: steps, interval: interval, onChange: onChange)
    }

    func stop() {
        watch?.stop()
        watch = nil
    }

    /// Looks at the file now.
    func check() { watch?.checkNow() }
}

/// One run of the watcher, from start to stop.
final class Watch {
    private let url: URL
    private let steps: FileWatcher.Steps
    private var onChange: ((String) -> Void)?
    /// Looking at a file on a network volume that does not answer can block, so each watch has its own queue.
    private let queue = DispatchQueue(label: "FileWatcher")
    private let timer: DispatchSourceTimer
    private var isStopped: Bool { timer.isCancelled }
    // Only used on `queue`.
    private var rule = ReloadRule()
    private var isReporting = false
    /// Guards `shown`, which `stop` lets go of at once, because a check can be stuck for ever.
    private let lock = NSLock()
    private(set) var shown: String?

    init(url: URL, shown: String?, steps: FileWatcher.Steps, interval: TimeInterval, onChange: @escaping (String) -> Void) {
        self.url = url
        self.shown = shown
        self.steps = steps
        self.onChange = onChange
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
    }

    func stop() {
        timer.cancel()
        onChange = nil
        lock.withLock { shown = nil }
    }

    func checkNow() { queue.sync(execute: check) }

    private func check() {
        guard !isReporting, !isStopped else { return }
        // Each step can take long, so the watch may be stopped after it.
        let version = steps.look(url.path)
        guard !isStopped, rule.shouldReload(version), let file = steps.open(url.path), !isStopped else { return }
        // If it is another file by now, or cannot be read, the next check decides again.
        guard file.version == version, let data = file.read(), !isStopped else { return }
        let text = steps.decode(data) // here, because it can take long, and so can the comparison
        guard !isStopped else { return }
        let isNew = lock.withLock { shown }.map { !steps.isSame(text, $0) } ?? true
        rule.didReload(version, isNew: isNew)
        guard isNew else { return }
        lock.withLock { shown = isStopped ? nil : text }
        isReporting = true
        DispatchQueue.main.async { [self] in
            onChange?(text)
            queue.async { [self] in isReporting = false }
        }
    }
}

/// A file that stays the same one while it is read, whatever happens at its path.
struct OpenFile {
    var version: FileVersion
    /// Nil if it cannot be read, or if it is emptied meanwhile.
    var read: () -> Data?

    /// Tests use the last three to change something at a certain moment.
    init?(path: String, didOpen: () -> Void = {}, willRead: @escaping (FileHandle) -> Void = { _ in },
          didRead: @escaping (FileHandle) -> Void = { _ in }) {
        // Without O_NONBLOCK, opening a pipe that has taken the place of the file would wait for its writer.
        let descriptor = open(path, O_RDONLY | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        didOpen()
        guard let version = FileVersion(descriptor: descriptor) else { return nil }
        self.version = version
        read = {
            willRead(handle)
            // Not to the end, which a program that keeps writing could move away faster than this reads.
            guard let data = try? handle.read(upToCount: version.size) ?? Data() else { return nil }
            didRead(handle)
            let isStillEmpty = FileVersion(descriptor: handle.fileDescriptor)?.isEmpty
            return data.isEmpty == version.isEmpty && isStillEmpty == version.isEmpty ? data : nil
        }
    }
}

/// Tells one version of a file from another without reading it.
struct FileVersion: Equatable {
    let size: Int
    var isEmpty: Bool { size == 0 }
    /// Some volumes store times in whole seconds, so a quick second edit can look like the same version.
    let canMissEdits: Bool
    private let numbers: [Int]

    /// Nil if it is not a file.
    init?(file info: stat) {
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        size = Int(info.st_size)
        canMissEdits = info.st_mtimespec.tv_nsec == 0 && info.st_size > 0
        numbers = [Int(info.st_dev), Int(truncatingIfNeeded: info.st_ino), info.st_mtimespec.tv_sec,
                   info.st_mtimespec.tv_nsec, info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
    }

    init?(descriptor: Int32) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        self.init(file: info)
    }

    /// Nil if there is no file.
    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        self.init(file: info)
    }
}

/// Decides after each check whether to reload.
struct ReloadRule {
    private var reloaded: FileVersion?
    private var last: FileVersion?
    /// The last two checks have found the same.
    private var isSettled = false
    /// Checks that found text in a version that was not the last one read. Starts again when a new text was read, and when
    /// the file stays as it was read.
    private var changes = 0
    /// Since the last reload.
    private var checks = 0
    /// In a row.
    private var emptyChecks = 0

    /// The version is nil if there is no file.
    mutating func shouldReload(_ version: FileVersion?) -> Bool {
        isSettled = version == last
        last = version
        checks += 1
        // Saving often starts by emptying the file, so an empty one gets two seconds.
        emptyChecks = version?.isEmpty == true ? emptyChecks + 1 : 0
        guard let version else { return false }
        if version == reloaded {
            if isSettled { changes = 0 }
            return version.canMissEdits && checks >= 10
        }
        if version.isEmpty { return emptyChecks > 8 }
        changes += 1 // Only text counts: what follows an empty file is often still being written.
        return isSettled || changes >= 3
    }

    /// The text can be new although the version is not, and the other way round.
    mutating func didReload(_ version: FileVersion?, isNew: Bool) {
        if isNew || isSettled { changes = 0 }
        reloaded = version
        checks = 0
    }
}
