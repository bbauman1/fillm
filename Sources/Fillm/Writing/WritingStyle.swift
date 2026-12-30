import Foundation
import NaturalLanguage
import Synchronization

enum Formality: Int, CaseIterable, Codable, Sendable {
    case texting, casual, natural, polished, formal

    var title: String {
        switch self {
        case .texting: "Texting"
        case .casual: "Casual"
        case .natural: "Natural"
        case .polished: "Polished"
        case .formal: "Formal"
        }
    }

    var hint: String {
        switch self {
        case .texting: "all lowercase, like a quick text"
        case .casual: "relaxed, without a full stop"
        case .natural: "what you said, tidied up"
        case .polished: "without the detours"
        case .formal: "written out in full"
        }
    }

    var marks: WritingStyle.Marks {
        switch self {
        case .texting: .init(capitals: false, capitalI: false, period: false, apostrophes: false)
        case .casual: .init(capitals: false, capitalI: false, period: false, apostrophes: true)
        case .natural, .polished, .formal: .init()
        }
    }
}

struct WritingStyle: Codable, Hashable, Sendable {
    struct Marks: Codable, Hashable, Sendable {
        var capitals = true
        var capitalI = true
        var period = true
        var apostrophes = true
    }

    struct Replacement: Codable, Hashable, Sendable, Identifiable {
        var id = UUID()
        var heard = ""
        var written = ""
    }

    struct AppStyle: Codable, Hashable, Sendable, Identifiable {
        var bundle: String
        var name: String
        var formality = Formality.natural
        var paragraphs = false
        var id: String { bundle }
    }

    var formality = Formality.natural
    var marks = Formality.natural.marks
    var fillers = true
    var replacements: [Replacement] = []
    var rewrite = true
    var instructions = ""
    var recordings = false
    var paragraphs = false
    var apps: [AppStyle] = []

    var isCustom: Bool { marks != formality.marks }

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), new = WritingStyle()
        formality = try c.decodeIfPresent(Formality.self, forKey: .formality) ?? new.formality
        marks = try c.decodeIfPresent(Marks.self, forKey: .marks) ?? formality.marks
        fillers = try c.decodeIfPresent(Bool.self, forKey: .fillers) ?? new.fillers
        replacements = try c.decodeIfPresent([Replacement].self, forKey: .replacements) ?? []
        rewrite = try c.decodeIfPresent(Bool.self, forKey: .rewrite) ?? new.rewrite
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        recordings = try c.decodeIfPresent(Bool.self, forKey: .recordings) ?? false
        paragraphs = try c.decodeIfPresent(Bool.self, forKey: .paragraphs) ?? false
        apps = try c.decodeIfPresent([AppStyle].self, forKey: .apps) ?? []
    }

    func used(in bundle: String?) -> WritingStyle {
        var style = self
        let own = apps.first { $0.bundle == bundle }
        if let own, own.formality != formality {
            style.formality = own.formality
            style.marks = own.formality.marks
        }
        style.paragraphs = own?.paragraphs ?? (paragraphs && !PasteStyle.isTerminal(bundle))
        return style
    }

    func apply(to heard: String) -> String { format(tidy(heard)) }

    func tidy(_ heard: String) -> String {
        guard paragraphs else { return tidyLine(heard) }
        return lines(of: Self.spokenBreaks(in: heard)) { tidyLine($0) }
    }

    static func spokenBreaks(in heard: String) -> String {
        heard.swapping(#"[,.;:]?[^\S\n]*\bnew paragraph\b[,.;:]?[^\S\n]*"#, with: "\n\n").swapping(#"[,.;:]?[^\S\n]*\bnew line\b[,.;:]?[^\S\n]*"#, with: "\n")
    }

    func format(_ tidied: String) -> String {
        guard paragraphs, tidied.contains("\n") else { return formatLine(tidied) }
        var plain = self
        plain.marks.period = false
        let all = tidied.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        func item(_ line: String) -> Substring? { line.firstMatch(of: /^[-•*]\s+/).map { line[$0.range.upperBound...] } }
        let done = all.enumerated().map { i, line -> String in
            if line.isEmpty { return "" }
            if let item = item(line) {
                let text = plain.formatLine(String(item))
                return text.isEmpty ? "" : "- " + text
            }
            let next = all[(i + 1)...].first { !$0.isEmpty }
            if line.hasSuffix(":"), next.flatMap(item) != nil { return plain.formatLine(line) + ":" }
            return formatLine(line)
        }
        return Self.joined(done)
    }

    private func lines(of text: String, _ work: (String) -> String) -> String {
        guard text.contains("\n") else { return work(text) }
        return Self.joined(text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? "" : work($0) })
    }

    private static func joined(_ lines: [String]) -> String {
        lines.joined(separator: "\n").swapping(#"\n{3,}"#, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tidyLine(_ heard: String) -> String {
        var text = Self.neat(heard)
        guard !text.isEmpty, Self.isEnglish(text) else { return text }
        if fillers { text = Self.withoutRepeats(Self.withoutFillers(text)) }
        if formality.rawValue >= Formality.polished.rawValue { text = Self.withoutDetours(text) }
        if formality == .formal { text = Self.writtenOut(text) }
        return Self.neat(text)
    }

    private func formatLine(_ tidied: String) -> String {
        var text = Self.neat(tidied)
        guard !text.isEmpty else { return text }
        let english = Self.isEnglish(text)
        if english, marks.apostrophes { text = Self.withApostrophes(text) }
        if english { text = marks.capitalI ? Self.capitalI(text) : Self.smallI(text) }
        if english, !marks.apostrophes { text = text.swapping(#"(?<=\p{L})['’](?=\p{L})"#, with: "") }
        text = marks.capitals ? Self.sentenceCase(text) : Self.lowercased(text)
        text = text.swapping(#"[,;:\s]+$"#, with: "")
        if marks.period {
            if let last = text.unicodeScalars.last, CharacterSet.alphanumerics.contains(last), last.value < 0x2E80 { text += "." }
        } else {
            text = text.swapping(#"(?<![.。])[.。]$"#, with: "")
        }
        return replaced(text)
    }

    func forRecording(_ line: String) -> String {
        guard recordings else { return line }
        var text = Self.neat(line)
        if fillers, Self.isEnglish(text) {
            let wasCapital = text.unicodeScalars.first.map(CharacterSet.uppercaseLetters.contains) ?? false
            text = Self.neat(Self.withoutRepeats(Self.withoutFillers(text)))
            if wasCapital { text = text.prefix(1).uppercased() + text.dropFirst() }
        }
        return replaced(text)
    }

    private func replaced(_ text: String) -> String {
        var text = text
        for r in replacements {
            let heard = r.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !heard.isEmpty else { continue }
            let words = heard.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#)
            let written = r.written.trimmingCharacters(in: .whitespacesAndNewlines)
            text = text.swapping(#"(?<![\p{L}\p{N}])"# + words + #"(?![\p{L}\p{N}])"#, with: NSRegularExpression.escapedTemplate(for: written))
        }
        return replacements.isEmpty ? text : Self.neat(text)
    }

    static func isEnglish(_ text: String) -> Bool {
        let words = text.split(whereSeparator: { !$0.isLetter })
        if !words.isEmpty, words.allSatisfy({ String($0).swapping("^" + filler + "$", with: "", caseless: false).isEmpty }) { return true }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage else { return text.unicodeScalars.allSatisfy(\.isASCII) }
        return language == .english || (recognizer.languageHypotheses(withMaximum: 3)[.english] ?? 0) > 0.3
    }

    /// A dot that begins a name, like in .env, ./scripts or ../evals, and doesn't end a sentence.
    private static let nameDot = #"\.(?=\.?[\p{L}\p{N}_/-])"#

    static func neat(_ text: String) -> String {
        text.swapping(#"\s+"#, with: " ")
            .swapping(#"\s+(?!"# + nameDot + #")([,.!?;:])"#, with: "$1")
            .swapping(#",(\s*,)+"#, with: ",")
            .swapping(#"([.!?…])\s*[,;:]"#, with: "$1")
            .swapping(#"[,;:]\s*(?!"# + nameDot + #")([.!?])"#, with: "$1")
            .swapping(#"^(?:[\s,;:]|\.(?![\p{L}\p{N}_/.-]))+"#, with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private static let filler = "(?:[Uu]m+|[Uu]h+|[Uu]hm+|[Ee]rm+|[Ee]r|[Hh]m+|[Mm]m+|[Mm]hm)"
    private static let joiners: Set<String> = ["to", "the", "a", "an", "of", "and", "or", "but", "so", "like", "for", "with", "in", "on", "at", "is", "are", "was", "were", "be",
                                               "i", "we", "you", "it", "he", "she", "they", "that", "this", "these", "those", "my", "your", "our", "its", "just", "very", "really",
                                               "can", "could", "would", "should", "will", "have", "has", "had", "do", "does", "did", "not", "if", "as", "by", "from", "about", "some"]

    static func withoutFillers(_ text: String) -> String {
        let started = text.swapping(#"(^|[.!?…]\s+)(?:"# + filler + #"(?![-'’\w])[,.…!?]*\s*)+"#, with: "$1", caseless: false)
        return started.swapping(#"(,)?\s*(?<![-'’\w])"# + filler + #"(?![-'’\w])(\s*(?:,|\.\.\.|…))?"#, caseless: false) { match, all in
            guard match.range(at: 1).location != NSNotFound else { return "" }
            let tail = NSRange(location: NSMaxRange(match.range), length: all.length - NSMaxRange(match.range))
            let next = all.rangeOfCharacter(from: CharacterSet.whitespaces.inverted, options: [], range: tail)
            guard next.location != NSNotFound, !".!?".contains(all.substring(with: next)) else { return "" }
            let letters = CharacterSet.letters.union(CharacterSet(charactersIn: "'’"))
            let end = all.rangeOfCharacter(from: letters, options: .backwards, range: NSRange(location: 0, length: match.range.location))
            guard end.location != NSNotFound else { return "" }
            let space = all.rangeOfCharacter(from: letters.inverted, options: .backwards, range: NSRange(location: 0, length: end.location))
            let start = space.location == NSNotFound ? 0 : NSMaxRange(space)
            let word = all.substring(with: NSRange(location: start, length: NSMaxRange(end) - start))
            return joiners.contains(word.lowercased()) ? "" : ","
        }
    }

    private static let emphasis: Set<String> = ["no", "yes", "yeah", "very", "really", "so", "okay", "ok", "bye", "wait", "well", "now", "please", "never", "go", "come", "more", "far", "long", "many", "much"]

    static func withoutRepeats(_ text: String) -> String {
        let apart = text.swapping(#"\b([\p{L}'’]+)(?:,\s+\1\b)+"#) { match, all in
            let word = all.substring(with: match.range(at: 1))
            return emphasis.contains(word.lowercased()) ? nil : word
        }
        return apart.swapping(#"\b(the|a|an|i|to|and|of|in|it|we|you|is|my|for|on|with|but|or|if|this|they|he|she)(?:\s+\1\b)+"#, with: "$1")
    }

    static func withoutDetours(_ text: String) -> String {
        text.swapping(#"(^|[.!?…]\s+)(?:so,? yeah|yeah,? so|okay,? so|ok,? so|so,? basically|so,? anyway)[,.]?\s+"#, with: "$1")
            .swapping(#"(^|[.!?…]\s+)(?:like|you know|i mean|basically|well|anyway)\s*,\s*"#, with: "$1")
            .swapping(#",\s*(?:like|you know|i mean|kind of|sort of|basically|i guess)\s*,"#, with: ",")
            .swapping(#",?\s*\b(?:you know|or something|or whatever|and stuff|and all that)(?=\s*[.!?]|\s*$)"#, with: "")
    }

    private static let longForms: [(String, String)] = [
        ("i'm", "I am"), ("i'll", "I will"), ("i've", "I have"), ("you're", "you are"), ("you'll", "you will"), ("you've", "you have"),
        ("we're", "we are"), ("we'll", "we will"), ("we've", "we have"), ("they're", "they are"), ("they'll", "they will"), ("they've", "they have"),
        ("it'll", "it will"), ("he'll", "he will"), ("she'll", "she will"), ("let's", "let us"),
        ("don't", "do not"), ("doesn't", "does not"), ("didn't", "did not"), ("can't", "cannot"), ("won't", "will not"), ("wouldn't", "would not"), ("shouldn't", "should not"),
        ("couldn't", "could not"), ("isn't", "is not"), ("aren't", "are not"), ("wasn't", "was not"), ("weren't", "were not"), ("haven't", "have not"), ("hasn't", "has not"),
        ("hadn't", "had not"), ("mustn't", "must not"), ("gonna", "going to"), ("wanna", "want to"), ("gotta", "have to"), ("kinda", "kind of"), ("sorta", "sort of"),
        ("lemme", "let me"), ("gimme", "give me"), ("dunno", "do not know"), ("yeah", "yes"), ("yep", "yes"), ("yup", "yes"), ("nope", "no"), ("cuz", "because"), ("'cause", "because"),
    ]

    static func writtenOut(_ text: String) -> String {
        // A bare ’s or ’d can also mean “has” or “had”. Leave uncertain cases alone.
        let clear = text
            .swapping(#"\b(it|that|there|here|what|who|where|how|he|she)['’]s(?=\s+been\b)"#, with: "$1 has")
            .swapping(#"\b(it|that|there|here|what|who|where|how|he|she)['’]s(?=\s+(?:fine|okay|ok|true|false|ready|late|early|possible|important)\b)"#, with: "$1 is")
            .swapping(#"\b(i|you|we|they|he|she|it)['’]d(?=\s+(?:(?:already|just|never)\s+)?(?:been|done|seen|gone|taken|written|deployed|finished|started|completed|released)\b)"#, with: "$1 had")
            .swapping(#"\b(i|you|we|they|he|she|it)['’]d(?=\s+(?:like|love|prefer|rather|be|have)\b)"#, with: "$1 would")
        return longForms.reduce(clear) { text, form in
            let short = NSRegularExpression.escapedPattern(for: form.0).replacingOccurrences(of: "'", with: "['’]")
            return text.swapping(#"(?<![\p{L}'’])"# + short + #"(?![\p{L}'’])"#) { match, all in
                let found = all.substring(with: match.range)
                let capital = found.unicodeScalars.first.map(CharacterSet.uppercaseLetters.contains) ?? false
                return capital ? form.1.prefix(1).uppercased() + form.1.dropFirst() : form.1
            }
        }
    }

    private static let missing = ["dont": "don't", "doesnt": "doesn't", "didnt": "didn't", "cant": "can't", "isnt": "isn't", "arent": "aren't", "wasnt": "wasn't", "werent": "weren't",
                                  "wouldnt": "wouldn't", "shouldnt": "shouldn't", "couldnt": "couldn't", "havent": "haven't", "hasnt": "hasn't", "hadnt": "hadn't", "im": "I'm", "ive": "I've",
                                  "youre": "you're", "youve": "you've", "theyre": "they're", "thats": "that's", "whats": "what's", "theres": "there's"]

    private static let contraction = #"(?<![\p{L}\p{N}_'’])(?:"# + missing.keys.sorted().joined(separator: "|") + #")(?![\p{L}\p{N}_'’])"#

    static func withApostrophes(_ text: String) -> String {
        // Restrict repairs to lowercase words. IM, Ive and identifiers can be intentional.
        text.swapping(contraction, caseless: false) { match, all in
            missing[all.substring(with: match.range)]
        }
    }

    static func capitalI(_ text: String) -> String {
        text.swapping(#"(?<![\p{L}\p{M}\p{N}_'’./\\-])i(?![\p{L}\p{M}\p{N}_/\\-]|\.[\p{L}\p{N}_])"#, with: "I", caseless: false)
    }

    static func smallI(_ text: String) -> String {
        text.swapping(#"(?<![\p{L}\p{M}\p{N}_'’./\\-])I(?!\.[\p{L}\p{N}_])(?=['’](?:m|ll|ve|d)\b|[\s,.!?;:]|$)"#, with: "i", caseless: false)
    }

    static func sentenceCase(_ text: String) -> String {
        text.swapping(#"(^|[.!?…]["”')\]]?\s+)(\p{Ll}[\p{L}\p{M}'’-]*)"#, caseless: false) { match, all in
            let at = match.range(at: 2).location
            let before = all.substring(with: NSRange(location: max(0, at - 5), length: min(5, at))).lowercased()
            let word = all.substring(with: match.range(at: 2))
            if word == "i" { return nil } // Pronoun case was handled before sentence case.
            guard word == word.lowercased(), !["e.g. ", "i.e. ", "vs. "].contains(where: before.hasSuffix) else { return nil }
            return all.substring(with: match.range(at: 1)) + word.prefix(1).uppercased() + word.dropFirst()
        }
    }

    static func lowercased(_ text: String) -> String {
        text.swapping(#"(?<![\p{L}\p{N}])\p{Lu}\p{Ll}+(?:['’]\p{Ll}+)?(?![\p{L}\p{N}])"#, caseless: false) { match, all in all.substring(with: match.range).lowercased() }
            .swapping(#"(?<![\p{L}\p{N}'’.-])A(?= \p{Ll})"#, with: "a", caseless: false)
    }

    static let sample = "Hey! Um, I told Sam I'm, I'm running late. So yeah, let's still grab dinner though, I'll be there by eight."
}

/// The same cleanup rules run for every phrase. Bound the cache because replacements
/// can also contain patterns from Settings.
private struct WritingPattern: Hashable {
    let source: String
    let caseless: Bool
    private static let cache = Mutex<[WritingPattern: NSRegularExpression]>([:])

    var regex: NSRegularExpression? {
        if let found = Self.cache.withLock({ $0[self] }) { return found }
        guard let made = try? NSRegularExpression(pattern: source, options: caseless ? [.caseInsensitive] : []) else { return nil }
        Self.cache.withLock {
            if $0.count >= 128 { $0.removeAll(keepingCapacity: true) }
            $0[self] = made
        }
        return made
    }
}

extension String {
    func swapping(_ pattern: String, with template: String, caseless: Bool = true) -> String {
        guard let regex = WritingPattern(source: pattern, caseless: caseless).regex else { return self }
        return regex.stringByReplacingMatches(in: self, range: NSRange(location: 0, length: utf16.count), withTemplate: template)
    }

    func swapping(_ pattern: String, caseless: Bool = true, _ make: (NSTextCheckingResult, NSString) -> String?) -> String {
        guard let regex = WritingPattern(source: pattern, caseless: caseless).regex else { return self }
        let all = self as NSString
        var start = 0, out = ""
        for match in regex.matches(in: self, range: NSRange(location: 0, length: all.length)) {
            guard let new = make(match, all) else { continue }
            out += all.substring(with: NSRange(location: start, length: match.range.location - start))
            out += new
            start = NSMaxRange(match.range)
        }
        guard start > 0 else { return self }
        out += all.substring(from: start)
        return out
    }
}
