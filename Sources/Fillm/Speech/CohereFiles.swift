import CryptoKit
import Foundation
import Synchronization

/// The files of the model: which, where, and getting them.
enum CohereFiles {
    static let repository = "FluidInference/cohere-transcribe-2.0-nano-coreml"
    /// Always this version, so that the checksums fit.
    static let revision = "e7abe35295a4d6e7cea3d8c81655f7223f10b31f"

    struct File: Sendable { let path: String, size: Int64, sha256: String }
    enum Problem: Error {
        case damaged, space(Int64)
        var text: String {
            switch self {
            case .damaged: return "The download was damaged. Fillm tries again."
            case .space(let bytes): return "Your disk is too full. Free up \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))."
            }
        }
    }

    private static let place = Mutex(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Fillm/Models/cohere-transcribe-2.0-nano"))
    /// Checks use their own.
    static var folder: URL {
        get { place.withLock { $0 } }
        set { place.withLock { $0 = newValue } }
    }
    static let total = files.reduce(0) { $0 + $1.size }

    /// A file only gets its name once its checksum was right.
    static var missing: [File] { files.filter { size(of: url($0)) != $0.size } }
    /// How many bytes are here, with those of a file that's halfway.
    static var have: Int64 { files.reduce(0) { $0 + (size(of: url($1)) ?? min(size(of: partial($1)) ?? 0, $1.size)) } }

    private static func url(_ f: File) -> URL { folder.appendingPathComponent(f.path) }
    private static func partial(_ f: File) -> URL { folder.appendingPathComponent(f.path + ".partial") }
    private static func size(of url: URL) -> Int64? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 }

    /// Room for the rest, and for what macOS makes of it.
    static func checkSpace() throws {
        let need = total - have + 700_000_000
        let parent = FileManager.default.homeDirectoryForCurrentUser
        if let free = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free > 0, free < need {
            throw Problem.space(need - free)
        }
    }

    /// Goes on where it stopped. `progress` gets the number of bytes that are here, on some other thread.
    @concurrent
    static func download(_ progress: @escaping @Sendable (Int64) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var noBackup = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? noBackup.setResourceValues(values)

        let fetcher = Fetcher()
        defer { fetcher.close() }
        for f in missing {
            try Task.checkCancellation()
            let to = url(f), half = partial(f)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (size(of: half) ?? 0) > f.size { try fm.removeItem(at: half) }
            let before = have - (size(of: half) ?? 0)
            if (size(of: half) ?? 0) < f.size {
                let from = URL(string: "https://\(CohereModel.host)/\(repository)/resolve/\(revision)/q8/\(f.path)")!
                try await fetcher.get(from, into: half) { progress(before + $0) }
            }
            guard size(of: half) == f.size, try checksum(of: half) == f.sha256 else {
                try? fm.removeItem(at: half)
                throw Problem.damaged
            }
            try? fm.removeItem(at: to)
            try fm.moveItem(at: half, to: to)
        }
    }

    private static func checksum(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1 << 22), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static let files: [File] = [
        File(path: "cohere_alignment_head.mlmodelc/analytics/coremldata.bin", size: 243,
             sha256: "80194757ad5bf93ade57a102ee9c1dd9af4537eb0d7090d47fcd88b0c2100f4f"),
        File(path: "cohere_decoder_cache_external_v4.mlmodelc/analytics/coremldata.bin", size: 243,
             sha256: "a41164899ccfa5303fe62d87796f4bf5df43bb415d72abc46f7b88c8b9d0cb08"),
        File(path: "cohere_encoder_v3.mlmodelc/analytics/coremldata.bin", size: 243,
             sha256: "c467108ec9242bedfdc18019cd433fd7af1aeaeee579b1ca7282f7cb78cc0287"),
        File(path: "cohere_alignment_head.mlmodelc/coremldata.bin", size: 738,
             sha256: "3477c0b78200a83872070a506e9dd0ab75118866750d23a3dccd5e35e4960abe"),
        File(path: "cohere_encoder_v3.mlmodelc/coremldata.bin", size: 758,
             sha256: "a8a91233101c67e7cf5b20651960075b78cb84ddfefe5ddcbf2ff364c1505192"),
        File(path: "cohere_decoder_cache_external_v4.mlmodelc/coremldata.bin", size: 1_127,
             sha256: "00c43be36ed504cc3a3b32c1e7b16e8ed41c9d8e55fdcf4a16f7def5a191cbba"),
        File(path: "cohere_alignment_head.mlmodelc/metadata.json", size: 3_485,
             sha256: "55194e468d8359eb432a81b07a4cabe459aeaac8b75d777457e10eb862c206b3"),
        File(path: "cohere_encoder_v3.mlmodelc/metadata.json", size: 3_600,
             sha256: "35483b73da322692e7900ed793e8aa8430a89da6bc436f021fee4d32a2e4a5ab"),
        File(path: "cohere_decoder_cache_external_v4.mlmodelc/metadata.json", size: 8_703,
             sha256: "75d4b5b4eaa8b5f590ec34092cb14fbf9b48de09f726930c09ddceb14c357008"),
        File(path: "cohere_alignment_head.mlmodelc/model.mil", size: 55_308,
             sha256: "7574ddbac4741b9bcd635998a5f2f1111e0d191db3e5e971de5c6fc900e54561"),
        File(path: "cohere_decoder_cache_external_v4.mlmodelc/model.mil", size: 193_766,
             sha256: "e01bc229146924fb5a8f5aa72f104dfd263ebe360189cc4a99815296ce29d386"),
        File(path: "vocab.json", size: 322_131,
             sha256: "43439bf10b6818ed8df748a119abd0c8bd8d4d783baf5fa470d3a16903311076"),
        File(path: "cohere_encoder_v3.mlmodelc/model.mil", size: 1_276_775,
             sha256: "f3e39a468d1056b3aaab655dc1d4a56fc51052c50f5ca75c647e4e72e7b1461a"),
        File(path: "alignment_tokenizer.json", size: 1_639_617,
             sha256: "f8cc0473d6eddf38289a2084c3a12bbf211911ff95819fe5f3ee43c113bb1587"),
        File(path: "cohere_alignment_head.mlmodelc/weights/weight.bin", size: 53_796_416,
             sha256: "f7d7d7f7b0554a406c1955d85b8a018df8e9460b08c18aae1d60f19a93540f2e"),
        File(path: "cohere_decoder_cache_external_v4.mlmodelc/weights/weight.bin", size: 167_981_120,
             sha256: "466109cd7329c4c821a9dcd6fe100280aa07a64c7f2882a40788243d6403417f"),
        File(path: "cohere_encoder_v3.mlmodelc/weights/weight.bin", size: 359_977_728,
             sha256: "6c7432dab450c7ada136c3b7efaceaac68cbddfba32c0cf664b07e79c8229475")
    ]
}

/// Adds to a file what's still missing of it, as it arrives. One file at a time.
private struct Fetcher: Sendable {
    private let receiver = Receiver()
    private let session: URLSession

    init() {
        // No cookies and no cache. Nothing is sent but which file is wanted.
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: receiver, delegateQueue: queue)
    }

    func close() { session.invalidateAndCancel() }

    func get(_ url: URL, into target: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        if !FileManager.default.fileExists(atPath: target.path) { FileManager.default.createFile(atPath: target.path, contents: nil) }
        let file = try FileHandle(forWritingTo: target)
        defer { try? file.close() }
        let have = Int64(try file.seekToEnd())
        var request = URLRequest(url: url)
        if have > 0 { request.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
        // Otherwise the sizes are of something that was compressed.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                receiver.transfer.withLock { $0 = Receiver.Transfer(file: file, have: have, progress: progress, done: c) }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }
}

/// What the session tells about the file that's on its way. It does so on one thread, but
/// not the one that asked.
private final class Receiver: NSObject, URLSessionDataDelegate, Sendable {
    struct Transfer {
        var file: FileHandle?
        var have: Int64 = 0
        var shown = Date.distantPast
        var progress: @Sendable (Int64) -> Void = { _ in }
        var done: CheckedContinuation<Void, any Error>?
        var problem: (any Error)?
    }

    let transfer = Mutex(Transfer())

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let goesOn = transfer.withLock { t in
            if code == 200, t.have > 0 {
                // It starts over.
                do { try t.file?.truncate(atOffset: 0); t.have = 0 } catch { t.problem = error }
            } else if code != 200, code != 206 { t.problem = URLError(.badServerResponse) }
            return t.problem == nil
        }
        completionHandler(goesOn ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let failed = transfer.withLock { t in
            do { try t.file?.write(contentsOf: data) } catch {
                t.problem = error
                return true
            }
            t.have += Int64(data.count)
            if Date().timeIntervalSince(t.shown) > 0.3 { t.shown = Date(); t.progress(t.have) }
            return false
        }
        if failed { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (done, problem) = transfer.withLock { t in
            defer { t.done = nil }
            return (t.done, t.problem ?? error)
        }
        if let problem { done?.resume(throwing: problem) } else { done?.resume() }
    }
}
