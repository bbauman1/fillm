import Foundation

/// Polish finished phrases while the next ones are being spoken. The final transcript
/// is authoritative: a pause can be a false start, and the destination app can change.
actor VoiceDraft {
    typealias Rewrite = @Sendable (String, WritingStyle) async -> String?
    private let style: WritingStyle
    private let rewrite: Rewrite
    private var sources: [String] = []
    private var written: [String] = []
    private var pending = ""
    private var preview = ""
    private typealias Job = Task<String?, Never>
    private var task: Job?
    private var running: [Int: Job] = [:]
    private var useCleanup = false
    private var ended = false

    init(style: WritingStyle, rewrite: @escaping Rewrite = Rewriter.rewrite) {
        self.style = style
        self.rewrite = rewrite
    }

    func receive(_ lines: [SpeechSegment], confirmed: Bool) {
        guard !ended, !useCleanup, !lines.isEmpty else { return }
        // Keep context across short phrases, and split at a sentence boundary when possible.
        let long = pending.utf8.count >= 600 || (pending.utf8.count >= 180 && pending.last.map { ".!?。！？".contains($0) } == true)
        if long, !style.paragraphs || !pending.lowercased().hasSuffix("new") {
            // Preserve a confirmed rewrite across the next phrase. Bound the queue
            // if the model falls behind instead of accumulating a day of work.
            guard preview == pending, let job = task, running.count < 4 else {
                fallBack()
                return
            }
            let index = sources.count
            sources.append(pending)
            written.append("")
            running[index] = job
            Task { [weak self] in await self?.store(job.value, at: index) }
            task = nil
            pending = ""
            clearPreview()
        }
        let text = VoiceNote.join([pending] + lines.map(\.text))
        if confirmed { pending = text }
        guard !text.isEmpty, text != preview else { return }
        clearPreview()
        preview = text
        task = Task.detached(priority: .userInitiated) { [style, rewrite] in
            guard !Task.isCancelled else { return nil }
            let tidy = style.tidy(text)
            guard !Task.isCancelled, !tidy.isEmpty else { return tidy }
            return await rewrite(tidy, style)
        }
    }

    private func store(_ result: String?, at index: Int) {
        guard !ended, running.removeValue(forKey: index) != nil else { return }
        guard let result else { return fallBack() }
        written[index] = result
    }

    private func clearPreview() {
        task?.cancel()
        task = nil
        preview = ""
    }

    private func fallBack() {
        useCleanup = true
        clearPreview()
        for job in running.values { job.cancel() }
        running.removeAll()
    }

    func cancel() {
        ended = true
        fallBack()
    }

    func finish(_ heard: String, using destination: WritingStyle) async -> String {
        ended = true
        defer { fallBack() }
        guard !heard.isEmpty else { return "" }
        guard !useCleanup || style != destination else { return destination.apply(to: heard) }
        let matches = style == destination && pending == preview && VoiceNote.join(sources + [pending]) == heard
        if !matches {
            fallBack()
            guard heard.utf8.count <= 1500 else { return destination.apply(to: heard) }
            let tidy = destination.tidy(heard)
            guard !tidy.isEmpty else { return "" }
            task = Task { [rewrite] in await rewrite(tidy, destination) }
        }
        guard let task else { return destination.apply(to: heard) }
        let jobs = running, earlier = matches ? written : []
        // One deadline for every outstanding piece. A timeout or failure uses
        // consistent cleanup throughout, without mixing polished and raw prose.
        let result = await within(2) { () -> [String] in
            var pieces = earlier
            for (index, job) in jobs {
                guard let answer = await job.value else { return [] }
                pieces[index] = answer
            }
            guard let tail = await task.value else { return [] }
            return pieces + [tail]
        }
        guard let pieces = result, !pieces.isEmpty else { return destination.apply(to: heard) }
        if pieces.count == 1 { return destination.format(pieces[0]) }
        guard destination.paragraphs else { return destination.format(VoiceNote.join(pieces)) }

        // Per-piece cleanup trims outer whitespace. Restore spoken breaks at either
        // edge before formatting, so the preceding sentence gets its punctuation.
        var groups: [String] = [], group: [String] = []
        for (source, piece) in zip(sources + [pending], pieces) {
            let broken = WritingStyle.spokenBreaks(in: source)
            func flush(_ count: Int) {
                guard count > 0 else { return }
                groups.append(VoiceNote.join(group))
                if count > 1 { groups.append("") }
                group.removeAll(keepingCapacity: true)
            }
            flush(broken.prefix { $0 == "\n" }.count)
            if !piece.isEmpty { group.append(piece) }
            if !broken.allSatisfy({ $0 == "\n" }) {
                flush(broken.reversed().prefix { $0 == "\n" }.count)
            }
        }
        groups.append(VoiceNote.join(group))
        return destination.format(groups.joined(separator: "\n"))
    }
}
