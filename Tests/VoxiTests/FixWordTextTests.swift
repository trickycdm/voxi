import Foundation
import Testing
@testable import Voxi

@Suite struct FixWordTextTests {
    private func texts(_ s: String) -> [String] { FixWordText.words(in: s).map(\.text) }

    private func spelling(_ text: String, _ range: ClosedRange<Int>) -> String {
        FixWordText.spelling(
            from: FixWordText.span(of: range, words: FixWordText.words(in: text), in: text))
    }

    // MARK: Tokenising

    @Test func splitsOnWhitespaceAndMarksLineBreaks() {
        let words = FixWordText.words(in: "  one  two\n\nthree\tfour ")
        #expect(words.map(\.text) == ["one", "two", "three", "four"])
        #expect(words.map(\.startsLine) == [false, false, true, false])
        #expect(words.map(\.id) == [0, 1, 2, 3])
    }

    @Test func splitsAfterEmDashButKeepsHyphens() {
        #expect(texts("Voxy—the well-known one") == ["Voxy—", "the", "well-known", "one"])
    }

    @Test func emptyAndBlankTextHaveNoWords() {
        #expect(texts("").isEmpty)
        #expect(texts(" \n ").isEmpty)
    }

    @Test func handlesEmojiAndVeryLongText() {
        #expect(texts("hi 👩‍👩‍👧 there") == ["hi", "👩‍👩‍👧", "there"])
        let long = Array(repeating: "word", count: 5000).joined(separator: " ")
        #expect(FixWordText.words(in: long).count == 5000)
    }

    // MARK: Cleaning

    @Test(arguments: [
        ("Voxy's,", "Voxy"),
        ("“Voxy’s”", "Voxy"),
        ("(Voxy).", "Voxy"),
        ("‘Voxy’", "Voxy"),
        ("Voxys'", "Voxys"),
        ("well-known,", "well-known"),
        ("O'Brien!", "O'Brien"),
        ("don’t", "don’t"),
        ("it's", "it's"),
        ("Voxy🎉", "Voxy"),
        ("—", ""),
        ("🎉", ""),
    ])
    func stripsPunctuationAndPossessive(raw: String, expected: String) {
        #expect(FixWordText.spelling(from: raw) == expected)
    }

    @Test func spanKeepsInnerTextAndStoredCollapsesIt() {
        #expect(spelling("I looped\nin, today.", 1...2) == "looped\nin")
        #expect(FixWordText.stored("looped,\n in") == "looped in")
        #expect(spelling("a b", 1...4) == "")
    }

    @Test func repeatedWordsAreSelectedByPosition() {
        let text = "in and in again"
        #expect(spelling(text, 2...2) == "in")
        #expect(FixWordText.words(in: text)[2].range.lowerBound > FixWordText.words(in: text)[0].range.lowerBound)
    }

    // MARK: Selection

    @Test func clickingNeighboursExtendsAndInsideNarrows() {
        var selection = WordSelection()
        selection.click(3)
        #expect(selection.range == 3...3)
        selection.click(4)
        #expect(selection.range == 3...4)
        selection.click(2)
        #expect(selection.range == 2...4)
        selection.click(3)
        #expect(selection.range == 3...3)
        selection.click(3)
        #expect(selection.range == nil)
        selection.click(1)
        selection.click(6)
        #expect(selection.range == 6...6)
    }

    @Test func selectionStopsAtFourWords() {
        var selection = WordSelection()
        for index in 0...3 { selection.click(index) }
        #expect(selection.range == 0...3)
        selection.click(4)
        #expect(selection.range == 4...4)
    }

    @Test func arrowKeysMoveAndExtend() {
        var selection = WordSelection()
        selection.move(by: 1, extending: false, wordCount: 10)
        #expect(selection.range == 0...0)
        selection.move(by: -1, extending: false, wordCount: 10)
        #expect(selection.range == 0...0)
        for _ in 0..<6 { selection.move(by: 1, extending: true, wordCount: 10) }
        #expect(selection.range == 0...3)
        selection.move(by: -1, extending: true, wordCount: 10)
        #expect(selection.range == 0...2)
        selection.move(by: 1, extending: false, wordCount: 10)
        #expect(selection.range == 3...3)

        var fromEnd = WordSelection()
        fromEnd.move(by: -1, extending: false, wordCount: 10)
        #expect(fromEnd.range == 9...9)
        var empty = WordSelection()
        empty.move(by: 1, extending: false, wordCount: 0)
        #expect(empty.range == nil)
    }

    // MARK: What Voxi heard

    private func heard(_ visible: String, raw: String, _ terms: [DictionaryTerm] = []) -> String {
        FixWordText.heard(visible: visible, raw: raw, dictionary: terms)
    }

    @Test func keepsTheVisibleWordsWhenTheRawTranscriptHasThem() {
        #expect(heard("Looped in", raw: "um looped in today") == "Looped in")
        #expect(heard("Voxy", raw: "voxy's here") == "Voxy")
    }

    @Test func findsTheSameLettersSpacedDifferently() {
        #expect(heard("looped-in", raw: "I looped in them") == "looped in")
        #expect(heard("Voxy", raw: "open vox y now") == "vox y")
    }

    @Test func findsTheMisspellingTheDictionaryRewrote() {
        let terms = [DictionaryTerm(canonical: "Voxi", variants: ["foxy", "Voxy"])]
        #expect(heard("Voxi", raw: "open Voxy now", terms) == "Voxy")
    }

    @Test func fallsBackToTheVisibleWords() {
        #expect(heard("Luupdin", raw: "something else entirely") == "Luupdin")
        #expect(heard("", raw: "anything") == "")
    }

    // MARK: Preview

    @Test func previewStartsNearTheChangeOnOneLine() {
        let original = String(repeating: "word ", count: 40) + "Voxy\nrocks."
        let fixed = original.replacingOccurrences(of: "Voxy", with: "Voxi")
        let preview = FixWordText.preview(of: fixed, original: original)
        #expect(preview.hasPrefix("…word"))
        #expect(preview.hasSuffix("Voxi rocks."))
        #expect(!preview.contains("\n"))
        #expect(FixWordText.preview(of: "Voxi rocks.", original: "Voxy rocks.") == "Voxi rocks.")
    }
}
