// Downloads the two models the phone runs, with progress the setup screen shows. Uses a background URLSession,
// so a download keeps going while the app is in the background and picks up again after a dropped connection.

import Foundation

/// Our copies on R2 (same bucket as the maps), uploaded unchanged from mlx-community's Hugging Face repos at the commit in
/// each folder name, with Qwen's license: `tools/release/r2-upload.mjs models`. Hosting them ourselves means a deleted or
/// renamed Hugging Face repo can't break first-run setup.
let modelHost = "https://pub-8e8246a9e76b4035ad440e9a10c7b024.r2.dev/models/"

public struct ModelSpec: Sendable {
    public let name: String     // the desktop's (Ollama) name, which the shared UI uses
    let folder: String
    let base: String            // a folder per pinned commit, so the files can't change under us
    let files: [(String, Int64)]
    public var bytes: Int64 { files.reduce(0) { $0 + $1.1 } }

    public static let chat = ModelSpec(
        name: "qwen3.5:4b", folder: "qwen3.5-4b-4bit",
        base: modelHost + "qwen3.5-4b-4bit/0e7ffd5c/",           // mlx-community/Qwen3.5-4B-4bit @ 0e7ffd5c629e
        files: [("config.json", 3366), ("tokenizer_config.json", 1139), ("chat_template.jinja", 7756),
                ("model.safetensors.index.json", 101_944), ("tokenizer.json", 19_989_343), ("model.safetensors", 3_034_300_695)])

    public static let embed = ModelSpec(
        name: "qwen3-embedding:0.6b", folder: "qwen3-embedding-0.6b-8bit",
        base: modelHost + "qwen3-embedding-0.6b-8bit/407ad232/", // mlx-community/Qwen3-Embedding-0.6B-8bit @ 407ad2329cd3
        files: [("config.json", 857), ("tokenizer_config.json", 5404), ("chat_template.jinja", 4116), ("generation_config.json", 117),
                ("special_tokens_map.json", 613), ("added_tokens.json", 707), ("model.safetensors.index.json", 49_731),
                ("tokenizer.json", 11_423_705), ("model.safetensors", 633_152_041)])

    /// Small one first, so search works as early as possible (same order as the desktop).
    public static let all = [embed, chat]
}

public final class ModelStore: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public enum State: String, Sendable { case idle, running, done, error }

    public let root: URL
    /// Called (on a background queue) when a model has finished downloading.
    public var onInstalled: (@Sendable (ModelSpec) -> Void)?
    /// Set by the app delegate when iOS wakes the app to finish background downloads.
    public var backgroundCompletion: (() -> Void)?

    private let lock = NSLock()
    private var state = State.idle, error: String?, started: Double?
    private var written: [Int: Int64] = [:]           // bytes so far, by task
    private var resume: [String: Data] = [:]          // resume data, by file URL
    private var session: URLSession!

    public init(root: URL) {
        self.root = root
        super.init()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true   // gigabytes that can be downloaded again
        var r = root
        try? r.setResourceValues(values)
        let config = URLSessionConfiguration.background(withIdentifier: "com.stillhereoffline.ios.models")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        // Downloads left running when the app last quit carry on; count them as this job.
        session.getAllTasks { tasks in
            if tasks.contains(where: { $0.state == .running }) { self.lock.withLock { self.state = .running; self.started = Date().timeIntervalSince1970 } }
        }
    }

    public func folder(_ m: ModelSpec) -> URL { root.appendingPathComponent(m.folder, isDirectory: true) }
    public func installed(_ m: ModelSpec) -> Bool { FileManager.default.fileExists(atPath: folder(m).appendingPathComponent(".complete").path) }

    private func have(_ m: ModelSpec, _ file: String, _ size: Int64) -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: folder(m).appendingPathComponent(file).path)
        return (attrs?[.size] as? NSNumber)?.int64Value == size
    }

    /// Download whatever is missing. Does nothing if a download is already running.
    public func start() {
        let jobs = lock.withLock { () -> [(ModelSpec, String)]? in
            guard state != .running else { return nil }
            state = .running; error = nil; started = Date().timeIntervalSince1970; written = [:]
            return ModelSpec.all.filter { !installed($0) }.flatMap { m in m.files.filter { !have(m, $0.0, $0.1) }.map { (m, $0.0) } }
        }
        guard let jobs else { return }
        for m in ModelSpec.all where !installed(m) { checkComplete(m) }
        if jobs.isEmpty { return finishIfIdle() }
        for (m, file) in jobs {
            let url = URL(string: m.base + file)!
            let data = lock.withLock { resume.removeValue(forKey: url.absoluteString) }
            let task = data.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
            task.taskDescription = m.folder + "/" + file
            task.resume()
        }
    }

    /// The fields the setup screen reads, in the desktop's shape (see firstrun.py).
    public func status() -> [String: Any] {
        lock.withLock {
            let missing = ModelSpec.all.filter { !installed($0) }
            let need = missing.reduce(Int64(0)) { $0 + $1.bytes }
            let present = missing.flatMap { m in m.files.filter { have(m, $0.0, $0.1) }.map(\.1) }.reduce(0, +)
            return ["state": state.rawValue, "error": error as Any? ?? NSNull(), "started": started as Any? ?? NSNull(),
                    "model": NSNull(), "target": ModelSpec.chat.name,
                    "done": present + written.values.reduce(0, +), "total": need,
                    "missing": missing.map(\.name), "need_bytes": need,
                    "models": Dictionary(uniqueKeysWithValues: ModelSpec.all.map { ($0.name, installed($0)) }),
                    "ready": missing.isEmpty]
        }
    }

    private func checkComplete(_ m: ModelSpec) {
        guard !installed(m), m.files.allSatisfy({ have(m, $0.0, $0.1) }) else { return }
        FileManager.default.createFile(atPath: folder(m).appendingPathComponent(".complete").path, contents: Data())
        onInstalled?(m)
    }

    private func finishIfIdle() {
        session.getAllTasks { tasks in
            guard !tasks.contains(where: { $0.state == .running }) else { return }
            self.lock.withLock {
                if self.state == .running { self.state = ModelSpec.all.allSatisfy(self.installed) ? .done : .error }
                if self.state == .error, self.error == nil { self.error = "The download stopped. Check your internet connection and try again." }
            }
        }
    }

    // MARK: URLSessionDownloadDelegate

    public func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64) {
        lock.withLock { written[downloadTask.taskIdentifier] = totalBytesWritten }
    }

    public func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let parts = downloadTask.taskDescription?.split(separator: "/", maxSplits: 1), parts.count == 2,
              let m = ModelSpec.all.first(where: { $0.folder == parts[0] }) else { return }
        // On a real phone iOS pauses and resumes big background downloads itself, so a finished file can
        // arrive under a 206 (Partial Content) answer. Any 2xx is fine; the size check below is what counts.
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            lock.withLock { error = "The download server answered with an error (\(code)). Try again later." }
            return
        }
        // The temporary file is deleted when this returns, so move it now.
        let name = String(parts[1])
        let dest = folder(m).appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: folder(m), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.moveItem(at: location, to: dest) } catch {
            lock.withLock { self.error = "Couldn't save the download. Is the phone out of space?" }
            return
        }
        if let size = m.files.first(where: { $0.0 == name })?.1, !have(m, name, size) {
            try? FileManager.default.removeItem(at: dest)
            lock.withLock { error = "A download arrived incomplete. Tap Try again." }
            return
        }
        checkComplete(m)
    }

    public func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError err: Error?) {
        if let err = err as NSError? {
            lock.withLock {
                if let data = err.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, let url = task.originalRequest?.url {
                    resume[url.absoluteString] = data
                }
                written[task.taskIdentifier] = nil
                if err.code != NSURLErrorCancelled { error = "The download stopped. Check your internet connection and try again." }
            }
        } else {
            lock.withLock { written[task.taskIdentifier] = nil }   // its bytes are on disk now and counted from there
        }
        finishIfIdle()
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { self.backgroundCompletion?(); self.backgroundCompletion = nil }
    }
}
