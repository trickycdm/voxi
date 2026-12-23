import Testing
@testable import Voxi

@Suite struct RefinementFillerTests {
    @Test func removesStandaloneUm() {
        #expect(RefinementRules.clean("Um, send the email") == "Send the email.")
    }

    @Test func removesUhMidSentence() {
        #expect(RefinementRules.clean("Send the email to, uh, John") == "Send the email to John.")
    }

    @Test func removesErm() {
        #expect(RefinementRules.clean("erm let me think about it") == "Let me think about it.")
    }

    @Test func summerKeepsItsUm() {
        #expect(RefinementRules.clean("plan the summer trip") == "Plan the summer trip.")
    }

    @Test func umbrellaKeepsItsUm() {
        #expect(RefinementRules.clean("Um, grab the umbrella") == "Grab the umbrella.")
    }

    @Test func uhHuhIsNotSplit() {
        #expect(RefinementRules.removeFillers("she said uh-huh") == "she said uh-huh")
    }

    @Test func repeatedFillers() {
        #expect(RefinementRules.clean("um, um, send it now") == "Send it now.")
    }

    @Test func youKnowRemovedWhenPauseDelimited() {
        #expect(RefinementRules.clean("You know, this is great") == "This is great.")
        #expect(RefinementRules.clean("It was, you know, fine") == "It was, fine.")
    }

    @Test func youKnowKeptInsideRealSentence() {
        #expect(RefinementRules.clean("do you know John") == "Do you know John.")
        #expect(RefinementRules.clean("let me know when you know the answer")
            == "Let me know when you know the answer.")
    }
}

@Suite struct RefinementCorrectionTests {
    @Test func fixtureSentence() {
        let input = "Send the report to John. Actually, scratch that. Send the report to Sarah instead."
        #expect(RefinementRules.clean(input) == "Send the report to Sarah instead.")
    }

    @Test func correctionAtStart() {
        #expect(RefinementRules.clean("Scratch that, send it to Sarah") == "Send it to Sarah.")
    }

    @Test func inlineCorrectionMidSentence() {
        #expect(RefinementRules.clean("Send it to John, scratch that, send it to Sarah")
            == "Send it to Sarah.")
    }

    /// Regression: "no wait" used to delete the whole sentence before it.
    @Test func noWaitDeletesNothing() {
        let input = "when I click save nothing happens and I think it's the validation no wait it's the API call"
        #expect(RefinementRules.clean(input)
            == "When I click save nothing happens and I think it's the validation no wait it's the API call.")
    }

    @Test func correctionAtEndCancelsPreviousSentence() {
        // "scratch that" with no continuation cancels what came before.
        #expect(RefinementRules.clean("Send the report to John. Scratch that.") == "")
    }

    @Test func multipleCorrectionsKeepLast() {
        let input = "Email Bob. Scratch that. Email Alice. Actually, scratch that. Email Carol."
        #expect(RefinementRules.clean(input) == "Email Carol.")
    }

    @Test func scratchThatSayKeepsOnlyContinuation() {
        #expect(RefinementRules.clean("scratch that, say email Bob about the launch")
            == "Email Bob about the launch.")
    }

    @Test func waitNoDeletesNothing() {
        #expect(RefinementRules.clean("Order pizza. Wait, no. Order sushi.")
            == "Order pizza. Wait, no. Order sushi.")
    }

    @Test func noWaitingIsNotACorrection() {
        #expect(RefinementRules.clean("there is no waiting list") == "There is no waiting list.")
    }

    @Test func plainTextUnchangedByCorrections() {
        #expect(RefinementRules.applyCorrections("Send the report to Sarah.")
            == "Send the report to Sarah.")
    }
}

@Suite struct RefinementLongCorrectionTests {
    /// Regression: unpunctuated speech is one sentence, and "scratch that"
    /// deleted all of it, the ban on publishing included.
    @Test func publishingBanSurvives() {
        let input = "right so for the release I need you to bump the version to zero point eight point zero in project dot yml and then um run xcodegen generate and then run the full test suite and if anything fails stop and tell me do not try to fix it yourself and do not publish the DMG under any circumstances until I've had a look at it actually scratch that last bit you can publish it as long as the release script is completely green and the appcast has been updated"
        let out = RefinementRules.clean(input)
        #expect(out.contains("do not publish the DMG under any circumstances"))
        #expect(out.contains("actually scratch that last bit"))
        #expect(out.hasPrefix("Right so for the release"))
    }

    @Test func limitIsTwentyFiveWords() {
        let words = { (n: Int) in Array(repeating: "word", count: n).joined(separator: " ") }
        #expect(RefinementRules.applyCorrections("\(words(25)) scratch that go") == "go")
        let long = "\(words(26)) scratch that go"
        #expect(RefinementRules.applyCorrections(long) == long)
    }

    @Test func longPreviousSentenceIsKept() {
        let long = Array(repeating: "word", count: 30).joined(separator: " ") + ". Scratch that."
        #expect(RefinementRules.applyCorrections(long) == long)
    }

    @Test func shortCorrectionStillAppliesAfterASkippedOne() {
        let long = Array(repeating: "word", count: 30).joined(separator: " ")
        #expect(RefinementRules.applyCorrections("\(long) scratch that. Call Bob scratch that call Ann.")
            == "\(long) scratch that. call Ann.")
    }
}

@Suite struct RefinementStutterTests {
    @Test(arguments: [
        ("show the the app", "show the app"),
        ("The the plan", "The plan"),
        ("I, I think", "I think"),
        ("we we we can", "we can"),
        ("to to to go", "to go"),
        ("and, and then", "and then"),
        ("a a new build", "a new build"),
        ("if If it works", "if it works"),
    ])
    func collapses(input: String, expected: String) {
        #expect(RefinementRules.collapseStutters(input) == expected)
    }

    @Test(arguments: [
        "I think that that is wrong", "she had had enough", "very very good", "no no don't",
        "log in in the morning", "carry on on Monday", "what it is is a bug", "it was so so",
        "I did it. It works", "Do it! It works", "is it? It is", "the theory", "a an",
        "it it's fine", "to to-do list", "when you click it, it breaks", "when you click it it breaks",
        "choose plan A, a simple one", "what are they for, for example", "that's who they are to, to be fair",
    ])
    func keeps(input: String) {
        #expect(RefinementRules.collapseStutters(input) == input)
    }

    @Test func collapsesAStutterSplitByAFiller() {
        #expect(RefinementRules.clean("open the um the file") == "Open the file.")
    }
}

@Suite struct RefinementCapitalizationTests {
    @Test func sentenceStartsCapitalized() {
        #expect(RefinementRules.clean("hello there. how are you") == "Hello there. How are you.")
    }

    @Test func standaloneIAndContractions() {
        #expect(RefinementRules.clean("i think i'm ready and i'll go") == "I think I'm ready and I'll go.")
    }

    @Test func iInsideWordsUntouched() {
        #expect(RefinementRules.clean("it is idiomatic") == "It is idiomatic.")
    }

    @Test func dottedNamesDoNotStartSentences() {
        #expect(RefinementRules.clean("build it with next.js please") == "Build it with next.js please.")
    }

    @Test func digitSentenceStartLeavesNextWordAlone() {
        #expect(RefinementRules.capitalize("done. 3 files remain here") == "Done. 3 files remain here")
    }
}

@Suite struct RefinementPunctuationTests {
    @Test func collapsesDuplicateSpaces() {
        #expect(RefinementRules.clean("send   the   report") == "Send the report.")
    }

    @Test func removesSpaceBeforePunctuation() {
        #expect(RefinementRules.clean("hello , world .") == "Hello, world.")
    }

    @Test func addsTerminalPunctuationForMultiWord() {
        #expect(RefinementRules.clean("send the report") == "Send the report.")
    }

    @Test func singleWordGetsNoTerminalPunctuation() {
        #expect(RefinementRules.clean("hello") == "Hello")
    }

    @Test func existingTerminalPunctuationKept() {
        #expect(RefinementRules.clean("is it ready?") == "Is it ready?")
        #expect(RefinementRules.clean("do it now!") == "Do it now!")
    }

    @Test func trailingCommaBecomesPeriod() {
        #expect(RefinementRules.clean("send the report,") == "Send the report.")
    }

    @Test func emptyAndWhitespaceTranscripts() {
        #expect(RefinementRules.clean("") == "")
        #expect(RefinementRules.clean("   \n\t ") == "")
    }
}

@Suite struct RefinementDictionaryTests {
    @Test func wrongCaseReplacedWithCanonical() {
        let terms = [DictionaryTerm(canonical: "Voxi")]
        #expect(RefinementRules.clean("i love voxi", dictionary: terms) == "I love Voxi.")
    }

    @Test func variantReplacedWithCanonical() {
        let terms = [DictionaryTerm(canonical: "GRDB", variants: ["gee are db", "gerdb"])]
        #expect(RefinementRules.clean("use gee are db for storage", dictionary: terms)
            == "Use GRDB for storage.")
        #expect(RefinementRules.clean("gerdb is fast", dictionary: terms) == "GRDB is fast.")
    }

    @Test func wordBoundarySafety() {
        let terms = [DictionaryTerm(canonical: "Cal")]
        #expect(RefinementRules.enforceDictionary("check my calendar", terms: terms)
            == "check my calendar")
        #expect(RefinementRules.enforceDictionary("ask cal about it", terms: terms)
            == "ask Cal about it")
    }

    @Test func multiWordCanonicalTerm() {
        let terms = [DictionaryTerm(canonical: "Claude Code", variants: ["cloud code"])]
        #expect(RefinementRules.clean("dispatch it to cloud code", dictionary: terms)
            == "Dispatch it to Claude Code.")
    }

    @Test func vocabularyFlowsThroughRefinerContext() async throws {
        let refiner = RuleBasedRefiner()
        let context = RefinementContext(vocabulary: ["WhisperKit"])
        let out = try await refiner.refine("use whisperkit for transcription", context: context)
        #expect(out == "Use WhisperKit for transcription.")
    }

    @Test func dictionaryProviderVariantsApply() async throws {
        let refiner = RuleBasedRefiner(dictionary: {
            [DictionaryTerm(canonical: "Wispr", variants: ["whisper flow"])]
        })
        let out = try await refiner.refine(
            "make it feel like whisper flow",
            context: RefinementContext()
        )
        #expect(out == "Make it feel like Wispr.")
    }
}

@Suite struct RuleBasedRefinerConnectionTests {
    @Test func rulesRefinerTestConnectionAlwaysSucceeds() async throws {
        try await RuleBasedRefiner().testConnection()
    }
}
