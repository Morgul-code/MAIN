import Foundation

// Deterministic inflection keys, independent of the installed NaturalLanguage
// models. Adapted from the inflection stages of the Russian Snowball algorithm
// (https://snowballstem.org/algorithms/russian/stemmer.html). No derivational
// suffix stripping: distinct concepts should not be merged merely by root.
// Verb rules are reserved for the explicit vocabulary: e.g. гранит is a noun
// and must not be reduced as if it were a verb.
// Short words, mixed-script identifiers and digits are preserved.
enum RussianInflection {
    private static let vowels = Set("аеиоуыэюя")
    private static let alphabet = Set("абвгдежзийклмнопрстуфхцчшщъыьэюя")

    private struct Ending: Sendable {
        let letters: [Character]
        let afterVowel: Bool
    }

    private static func endings(_ plain: String, afterA: String = "") -> [Ending] {
        let entries = plain.split(separator: " ").map { Ending(letters: Array($0), afterVowel: false) } +
            afterA.split(separator: " ").map { Ending(letters: Array($0), afterVowel: true) }
        return entries.sorted { $0.letters.count > $1.letters.count }
    }

    private static let gerund = endings("ив ивши ившись ыв ывши ывшись", afterA: "в вши вшись")
    private static let reflexive = endings("ся сь")
    private static let adjective = endings("ее ие ые ое ими ыми ей ий ый ой ем им ым ом его ого ему ому их ых ую юю ая яя ою ею")
    private static let participle = endings("ивш ывш ующ", afterA: "ем нн вш ющ щ")
    private static let verb = endings("ила ыла ена ейте уйте ите или ыли ей уй ил ыл им ым ен ило ыло ено ят ует уют ит ыт ены ить ыть ишь ую ю",
                                     afterA: "ла на ете йте ли й л ем н ло но ет ют ны ть ешь нно")
    private static let noun = endings("а ев ов ие ье е иями ями ами еи ии и ией ей ой ий й иям ям ием ем ам ом о у ах иях ях ы ь ию ью ю ия ья я")
    private static let finalI = endings("и")
    private static let softSign = endings("ь")

    static func key(_ word: String) -> String { inflect(word, verbOnly: false) }

    static func verbKey(_ word: String) -> String { inflect(word, verbOnly: true) }

    static func isInfinitive(_ word: String) -> Bool {
        let plain = word.hasSuffix("ся") || word.hasSuffix("сь") ? String(word.dropLast(2)) : word
        return ["ть", "ти", "чь"].contains { plain.hasSuffix($0) }
    }

    private static func inflect(_ word: String, verbOnly: Bool) -> String {
        var letters = Array(word)
        guard letters.count >= 4, letters.allSatisfy(alphabet.contains),
              let first = letters.firstIndex(where: vowels.contains) else { return word }
        let rv = first + 1
        // At least three letters remain; conservative for short proper names.
        func strip(_ candidates: [Ending]) -> Bool {
            for suffix in candidates {
                let start = letters.count - suffix.letters.count
                guard start >= max(3, rv), letters.suffix(suffix.letters.count).elementsEqual(suffix.letters) else { continue }
                if suffix.afterVowel && (start <= rv || !["а", "я"].contains(letters[start - 1])) {
                    continue
                }
                letters.removeLast(suffix.letters.count)
                return true
            }
            return false
        }
        if verbOnly {
            if !strip(gerund) {
                _ = strip(reflexive)
                _ = strip(verb)
            }
        } else {
            if strip(adjective) {
                _ = strip(participle)
            } else {
                _ = strip(noun)
            }
            _ = strip(finalI)
            _ = strip(softSign)
        }
        return String(letters)
    }
}
