import Foundation
import NaturalLanguage

struct SearchQuery: Sendable {
    let text: String
    let webText: String
    private let phrase: String
    private let subject: String?
    private let terms: [String]
    private let modifiers: [String]
    private let scopeTerms: [String]
    private let contextTerms: [String]

    private static let stopWords: Set<String> = [
        "帮", "我", "找", "找出", "一下", "的", "是", "指", "有", "都", "哪些", "哪个", "什么", "哪种",
        "关于", "请", "请问", "查找", "怎么", "如何", "为什么", "有哪些", "有什么", "是什么", "文档", "文件",
        "what", "which", "who", "where", "how", "is", "are", "a", "an", "the", "of", "for", "to", "and", "some", "please"
    ]
    private static let refinements: Set<String> = [
        "免费", "收费", "付费", "开源", "推荐", "最新", "价格", "free", "paid", "price", "pricing", "latest"
    ]

    init(_ text: String, context: [String] = []) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = self.text.replacingOccurrences(
            of: #"^(?:(?:请问|请(?=\s|帮我|搜索|搜一下|查一下|找一下)|帮我|我想知道|搜索一下|搜索下(?!拉)|搜一下|搜下|查一下|查下|找一下|找下|(?:搜索|查找)(?=\s))[\s，,：:]*)+"#,
            with: "", options: .regularExpression
        )
        webText = cleaned.isEmpty ? self.text : cleaned
        let normalized = Self.normalized(webText)
        phrase = normalized

        let question = normalized.range(of: #"^什么是|有哪些|有什么|是什么|是指什么|什么意思|(?:应该|可以|是|该)?(?:怎么|如何)|为什么"#,
                                    options: .regularExpression)
        let trimmed = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let leading = question.map { String(normalized[..<$0.lowerBound]).trimmingCharacters(in: trimmed) } ?? normalized
        let tail = question.map { String(normalized[$0.upperBound...]).trimmingCharacters(in: trimmed) } ?? ""
        let topic = leading.components(separatedBy: "的").last?.trimmingCharacters(in: trimmed) ?? leading
        let topicWords = Self.focusWords(in: topic)
        let hasScope = (question != nil || cleaned != self.text) && topic != leading && !topicWords.isEmpty
        let anchor = leading.isEmpty && phrase.hasPrefix("什么是") ? tail : hasScope ? topic : leading
        let anchorWords = Self.words(in: anchor)
        subject = (question != nil || hasScope) && !anchorWords.isEmpty && anchor.count <= 30 &&
            !anchorWords.contains(where: Self.refinements.contains) ? anchor : nil

        let isGenericTail = tail.range(of: #"^(?:做|弄|处理|操作|实现|办)(?:的|呢|好|了|啊)?$"#,
                                       options: .regularExpression) != nil
        let searchText = [anchor, isGenericTail || anchor == tail ? "" : tail].joined(separator: " ")
        let primary = Self.focusWords(in: searchText)
        terms = Array(primary.prefix(8))
        modifiers = terms.allSatisfy(Self.refinements.contains) ? [] : Self.words(in: phrase).filter(Self.refinements.contains)
        if hasScope, let separation = leading.range(of: "的", options: .backwards) {
            scopeTerms = Self.focusWords(in: String(leading[..<separation.lowerBound])).filter { !primary.contains($0) }
        } else {
            scopeTerms = []
        }
        contextTerms = Array(context.flatMap(Self.words).filter { $0.count > 1 }.prefix(12))
    }

    private static func focusWords(in value: String) -> [String] {
        let tokens = words(in: value)
        let significant = tokens.filter { $0.count > 1 }
        let candidates = significant.isEmpty ? tokens : significant
        let focus = candidates.filter { !refinements.contains($0) }
        return focus.isEmpty ? candidates : focus
    }

    var indexTerms: [String] {
        if let subject { return [subject] + Array(terms.filter { !Self.contains($0, in: subject) }.prefix(5)) }
        return terms.isEmpty ? [phrase] : Array(terms.prefix(6))
    }

    var cloudKeyword: String {
        subject ?? terms.max { $0.count < $1.count } ?? webText
    }

    var excerptTerms: [String] {
        [phrase] + (subject.map { [$0] } ?? []) + terms + modifiers
    }

    func score(_ value: String) -> Int {
        guard !value.isEmpty else { return 0 }
        let content = Self.normalized(value)
        let exact = Self.contains(phrase, in: content)
        let topic = subject.map { Self.contains($0, in: content) }
        let matched = terms.filter { Self.matchesWord($0, in: content) }.count
        let required = terms.count <= 3 ? terms.count : (terms.count * 2 + 2) / 3
        guard exact || (topic != false && required > 0 && matched >= required) else { return 0 }
        let refined = modifiers.filter { Self.contains($0, in: content) }.count
        let contextBonus = contextTerms.contains { Self.contains($0, in: content) } ? 1 : 0
        let scoped = scopeTerms.filter { Self.matchesWord($0, in: content) }.count
        return 1 + scoped * 4 + (exact ? 24 : 0) + (topic == true ? 12 : 0) + matched * 6 + refined * 5 + contextBonus
    }

    func rankWeb(_ hits: [SearchHit]) -> (hits: [SearchHit], usesProviderOrder: Bool) {
        let ranked = hits.enumerated().compactMap { index, hit -> (Int, Int, SearchHit)? in
            let combined = score(hit.title + "\n" + hit.snippet)
            guard combined > 0 else { return nil }
            return (combined + score(hit.title) * 2, index, hit)
        }
        if ranked.isEmpty {
            return (Array(hits.prefix(5)), !hits.isEmpty)
        }
        let ordered = ranked.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 > $1.0 }
        return (ordered.prefix(8).map { $0.2 }, false)
    }

    private static func words(in input: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = input
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = input
        var words: [String] = []
        var seen = Set<String>()
        tokenizer.enumerateTokens(in: input.startIndex..<input.endIndex) { range, _ in
            let raw = String(input[range])
            var word = normalized(raw)
            if raw.count > 3, raw.hasSuffix("s"), raw.utf8.allSatisfy({ (97...122).contains($0) }) {
                let (lemma, _) = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma)
                word = lemma?.rawValue ?? word
            }
            if word.contains(where: { $0.isLetter || $0.isNumber }),
               !stopWords.contains(word), seen.insert(word).inserted { words.append(word) }
            return true
        }
        return words
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func matchesWord(_ term: String, in text: String) -> Bool {
        if contains(term, in: text) { return true }
        guard term.count >= 4, term.utf8.allSatisfy({ (97...122).contains($0) }) else { return false }
        if term.hasSuffix("y") { return contains(String(term.dropLast()) + "ies", in: text) }
        return contains(term + "s", in: text) || contains(term + "es", in: text)
    }

    private static func contains(_ term: String, in text: String) -> Bool {
        guard let first = term.first, let last = term.last else { return false }
        guard term.utf8.allSatisfy({ $0 < 128 }) else { return text.contains(term) }
        func asciiWord(_ ch: Character) -> Bool { ch.isASCII && (ch.isLetter || ch.isNumber) }
        let matchLeft = asciiWord(first)
        let matchRight = asciiWord(last)
        var start = text.startIndex
        while let range = text.range(of: term, range: start..<text.endIndex) {
            let left = !matchLeft || range.lowerBound == text.startIndex ||
                !asciiWord(text[text.index(before: range.lowerBound)])
            let right = !matchRight || range.upperBound == text.endIndex || !asciiWord(text[range.upperBound])
            if left && right { return true }
            start = text.index(after: range.lowerBound)
        }
        return false
    }
}
