import AppKit
import SwiftUI

/// State for the "Fix a Word" sheet. The decisions are in `FixWordText`,
/// `WordSelection` and `DictionaryTeaching`; this holds what the user has done.
@MainActor
@Observable
final class FixWordModel {
    let entry: HistoryEntry
    let words: [FixWordText.Word]
    private(set) var selection = WordSelection()
    var correction = "" {
        didSet { if correction != oldValue { moveAgreed = false } }
    }
    /// The user has agreed to take a spelling away from another entry.
    var moveAgreed = false
    private(set) var entries: [DictionaryEntry] = []
    private(set) var errorMessage: String?
    private(set) var saving = false

    private let service: FixWordService
    private let isOrdinaryWord: @MainActor (String) -> Bool

    init(
        entry: HistoryEntry,
        service: FixWordService,
        isOrdinaryWord: @escaping @MainActor (String) -> Bool = FixWordModel.isEnglishWord
    ) {
        self.entry = entry
        self.words = FixWordText.words(in: entry.finalText)
        self.service = service
        self.isOrdinaryWord = isOrdinaryWord
    }

    /// The system spell checker, on-device. Lower-cased input means names
    /// that only pass when capitalised do not count as ordinary words.
    static func isEnglishWord(_ word: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(
            of: word, startingAt: 0, language: "en_GB", wrap: false,
            inSpellDocumentWithTag: 0, wordCount: nil
        ).location == NSNotFound
    }

    func load() async {
        do {
            entries = try await service.dictionary.all()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func click(_ index: Int) {
        selection.click(index)
        moveAgreed = false
    }

    func move(by delta: Int, extending: Bool) {
        selection.move(by: delta, extending: extending, wordCount: words.count)
        moveAgreed = false
    }

    /// The selection as the dictation shows it, without surrounding punctuation.
    var visible: String {
        guard let range = selection.range else { return "" }
        return FixWordText.spelling(
            from: FixWordText.span(of: range, words: words, in: entry.finalText))
    }

    /// What the dictionary will listen for.
    var heard: String {
        let heard = FixWordText.heard(
            visible: visible, raw: entry.rawTranscript,
            dictionary: entries.map(DictionaryTerm.init))
        // The raw transcript already had the right spelling and something
        // later changed it: learn what is on screen instead.
        return heard == typed && visible != typed ? FixWordText.stored(visible) : heard
    }

    private var typed: String {
        correction.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    var plan: DictionaryTeaching.Plan {
        DictionaryTeaching.plan(
            heard: heard, corrected: correction, entries: entries, allowMove: moveAgreed)
    }

    /// Claims on the spellings involved, whether or not the move is agreed.
    var claims: [DictionaryTeaching.Claim] {
        guard case .conflict(let claims) = DictionaryTeaching.plan(
            heard: heard, corrected: correction, entries: entries) else { return [] }
        return claims
    }

    var canSave: Bool {
        if saving { return false }
        if case .apply = plan { return true }
        return false
    }

    var preview: String? {
        guard case .apply(let change) = plan else { return nil }
        let fixed = DictionaryTeaching.fixing(
            entry.finalText, term: change.term, heard: [heard, visible])
        return FixWordText.preview(of: fixed, original: entry.finalText)
    }

    var warning: String? {
        guard case .apply(let change) = plan, !change.save.isEmpty else { return nil }
        return DictionaryTeaching.ordinaryPhraseWarning(
            heard: heard, corrected: change.term, isOrdinaryWord: isOrdinaryWord)
    }

    /// Why Save is unavailable, when that is not obvious.
    var problem: String? {
        guard selection.range != nil else { return nil }
        if heard.isEmpty { return "There is no word in that selection." }
        switch plan {
        case .rejected(.identical): return "That is what Voxi already has."
        case .rejected(.tooLong):
            return "Choose \(DictionaryTeaching.maxHeardWords) words or fewer."
        case .rejected(.repeats):
            return "“\(heard)” is part of “\(typed)”, so Voxi would repeat words. "
                + "Select the whole phrase instead."
        default: return nil
        }
    }

    /// True when the dictionary and history were updated.
    func save() async -> Bool {
        guard canSave else { return false }
        saving = true
        defer { saving = false }
        do {
            let result = try await service.teach(
                entryID: entry.id, heard: heard, visible: visible,
                corrected: correction, allowMove: moveAgreed)
            if case .apply = result { return true }
            // The dictionary changed under the sheet: show the new state.
            moveAgreed = false
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
        return false
    }
}

/// Sheet for teaching Voxi a word: click what it got wrong, type what it
/// should be.
struct FixWordView: View {
    @State private var model: FixWordModel
    @State private var wordsHeight: CGFloat = 0
    @FocusState private var focus: Field?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private enum Field { case words, correction }

    private static let maxWordsHeight: CGFloat = 220

    init(model: FixWordModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.lg) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text("Fix a Word")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.voxiInk)
                Text("Click the word Voxi got wrong. Click the word next to it to take both.")
                    .font(.callout)
                    .foregroundStyle(Color.voxiInk2)
            }
            wordList
            correctionFields
            buttons
        }
        .padding(Theme.Space.xl)
        .frame(width: 520)
        .background(Color.voxiPaper)
        .defaultFocus($focus, .words)
        .task { await model.load() }
    }

    private var wordList: some View {
        ScrollViewReader { scroller in
            ScrollView {
                WordFlowLayout(spacing: 2, lineSpacing: Theme.Space.xs) {
                    ForEach(model.words) { word in
                        wordButton(word)
                            .layoutValue(key: StartsLine.self, value: word.startsLine)
                            .id(word.id)
                    }
                }
                .padding(Theme.Space.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: WordsHeight.self, value: geometry.size.height)
                })
            }
            .onPreferenceChange(WordsHeight.self) { height in
                MainActor.assumeIsolated { wordsHeight = height }
            }
            .onChange(of: model.selection.head) { _, head in
                if let head { scroller.scrollTo(head) }
            }
        }
        .frame(height: min(wordsHeight, Self.maxWordsHeight))
        .background(Color.voxiCard, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay {
            if focus == .words {
                RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(.tint, lineWidth: 1)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .words)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            model.move(
                by: press.key == .leftArrow ? -1 : 1,
                extending: press.modifiers.contains(.shift))
            return .handled
        }
        .onKeyPress(.return) {
            // With a finished correction, Return belongs to Save.
            guard model.selection.range != nil, !model.canSave else { return .ignored }
            focus = .correction
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Words in this dictation")
        .accessibilityHint("Arrow keys choose a word; add Shift to take more than one")
    }

    private func wordButton(_ word: FixWordText.Word) -> some View {
        let selected = model.selection.contains(word.id)
        return Button {
            model.click(word.id)
            // VoiceOver keeps its place so a second word can be added.
            if model.selection.range != nil, !voiceOver { focus = .correction }
        } label: {
            Text(word.text)
                .foregroundStyle(selected ? Color.voxiPaper : Color.voxiInk)
                .padding(.horizontal, Theme.Space.xs)
                .padding(.vertical, 2)
                .background(
                    selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.control / 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The list is one keyboard stop; 400 words must not be 400 Tab presses.
        .focusable(false)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var correctionFields: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.md, verticalSpacing: Theme.Space.sm) {
                GridRow {
                    Text("Voxi heard").voxiPlaque().gridColumnAlignment(.trailing)
                    Text(model.heard.isEmpty ? "Nothing selected yet" : model.heard)
                        .foregroundStyle(model.heard.isEmpty ? Color.voxiInk3 : Color.voxiInk)
                        .lineLimit(1)
                }
                GridRow {
                    Text("Should be").voxiPlaque()
                    TextField("Should be", text: $model.correction, prompt: Text("The right spelling"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .correction)
                        .onSubmit(save)
                }
                GridRow {
                    Text("Preview").voxiPlaque()
                    Text(model.preview ?? "—")
                        .font(.callout)
                        .foregroundStyle(model.preview == nil ? Color.voxiInk3 : Color.voxiInk2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            notes
        }
    }

    @ViewBuilder
    private var notes: some View {
        if let problem = model.problem {
            note(problem, systemImage: "info.circle", tint: .voxiInk3)
        }
        if let warning = model.warning {
            note(warning, systemImage: "exclamationmark.triangle", tint: .voxiWarning)
        }
        ForEach(Array(model.claims.enumerated()), id: \.offset) { _, claim in
            note(describe(claim), systemImage: "arrow.left.arrow.right", tint: .voxiWarning)
        }
        if !model.claims.isEmpty {
            Toggle("Move it in my dictionary", isOn: $model.moveAgreed)
                .foregroundStyle(Color.voxiInk)
        }
        if let error = model.errorMessage {
            note(error, systemImage: "xmark.octagon", tint: .voxiDanger)
        }
    }

    private func note(_ text: String, systemImage: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(Color.voxiInk2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    private func describe(_ claim: DictionaryTeaching.Claim) -> String {
        switch claim {
        case .heardIsTerm(let term):
            "“\(term)” is a word in your dictionary. Moving it makes it, and its misspellings, "
                + "change to your new spelling."
        case .heardIsVariant(let term):
            "“\(model.heard)” is already listed as a misspelling of “\(term)”."
        case .correctionIsVariant(let term):
            "Your new spelling is listed as a misspelling of “\(term)”."
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save", action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSave)
        }
    }

    private func save() {
        Task {
            if await model.save() { dismiss() }
        }
    }
}

private struct WordsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct StartsLine: LayoutValueKey {
    static let defaultValue = false
}

/// Lays words out left to right, wrapping at the width and at line breaks.
private struct WordFlowLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        let width = bounds.width
        for (subview, frame) in zip(subviews, arrange(subviews, width: width).frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            // A word wider than the line (a URL) wraps inside its own frame.
            if size.width > width {
                size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            if x > 0, x + size.width > width || subview[StartsLine.self] {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            widest = max(widest, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return (frames, CGSize(width: width.isFinite ? width : widest, height: y + lineHeight))
    }
}
