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
    private var task: Task<String, Never>?
    private var ready: String?
    private var ended = false

    init(style: WritingStyle, rewrite: @escaping Rewrite = Rewriter.rewrite) {
        self.style = style
        self.rewrite = rewrite
    }

    func receive(_ lines: [SpeechSegment], confirmed: Bool) {
        guard !ended, !lines.isEmpty else { return }
        // Keep context across short phrases, and split at a sentence boundary when possible.
        let long = pending.utf8.count >= 600 || (pending.utf8.count >= 180 && pending.last.map { ".!?。！？".contains($0) } == true)
        if long, !style.paragraphs || !pending.lowercased().hasSuffix("new") {
            sources.append(pending)
            let answer = preview == pending ? ready : nil
            written.append(answer ?? style.tidy(pending))
            pending = ""
            clearPreview()
        }
        let text = VoiceNote.join([pending] + lines.map(\.text))
        if confirmed { pending = text }
        guard !text.isEmpty, text != preview else { return }
        clearPreview()
        preview = text
        task = Task { [weak self, style, rewrite] in
            guard !Task.isCancelled else { return "" }
            let tidy = style.tidy(text)
            guard !Task.isCancelled, !tidy.isEmpty else { return tidy }
            let answer = await rewrite(tidy, style) ?? tidy
            if !Task.isCancelled { await self?.remember(answer, for: text) }
            return answer
        }
    }

    private func remember(_ answer: String, for source: String) {
        if preview == source { ready = answer }
    }

    private func clearPreview() {
        task?.cancel()
        task = nil
        preview = ""
        ready = nil
    }

    func cancel() {
        ended = true
        clearPreview()
    }

    func finish(_ heard: String, using destination: WritingStyle) async -> String {
        ended = true
        defer { clearPreview() }
        guard !heard.isEmpty else { return "" }
        let matches = style == destination && VoiceNote.join(sources + [pending]) == heard
        let last = matches ? pending : heard
        if !matches || last != preview {
            clearPreview()
            let tidy = destination.tidy(last)
            if !tidy.isEmpty, tidy.utf8.count <= 1500 {
                task = Task { [rewrite] in await rewrite(tidy, destination) ?? tidy }
            } else {
                ready = tidy
            }
        }
        var result = ready
        if result == nil, let task { result = await within(2) { await task.value } }
        let tail = result ?? destination.tidy(last)
        guard matches, !sources.isEmpty else { return destination.format(tail) }
        let pieces = written + [tail]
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
