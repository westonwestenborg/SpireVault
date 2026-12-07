import SwiftUI
import VaultCore

struct CoachResearchPanel: View {
    @EnvironmentObject private var state: AppState
    @State private var question = ""
    @State private var lessonDraft: CoachLessonDraft?

    var body: some View {
        let service = state.aiService
        let query = question.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 10) {
            Text("Research sends your question and game build to OpenAI with web search. Ask a public question and name the character, card, or mechanic.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Ask about Slay the Spire 2 strategy", text: $question, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
            HStack {
                Button("Search the web") {
                    lessonDraft = nil
                    Task { await service.research(query) }
                }
                .disabled(query.isEmpty || query.count > OpenAICoachResearch.questionLimit || service.isResearching)
                if service.isResearching {
                    ProgressView().controlSize(.small)
                    Text("Researching…").font(.footnote)
                }
            }
            if query.count > OpenAICoachResearch.questionLimit {
                Text("Use up to \(OpenAICoachResearch.questionLimit) characters.").font(.footnote)
            }
            if let asked = service.researchQuestion {
                Text(asked).font(.callout.weight(.semibold)).textSelection(.enabled)
            }
            if let message = service.researchError {
                Text(message).font(.callout).foregroundStyle(.orange)
            }
            if let response = service.researchResponse {
                if let notice = response.notice {
                    Text(notice).font(.callout.weight(.semibold)).foregroundStyle(.orange)
                }
                ForEach(Array(response.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(underlinedLinks(in: paragraph.attributedText()))
                        .font(.callout)
                        .tint(.orange)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(usageCaption(response)).font(.footnote).foregroundStyle(.secondary)
                if let lessonDraft {
                    Divider()
                    CoachLessonsPanel(draft: lessonDraft, onFinish: { self.lessonDraft = nil })
                } else if let release = service.researchRelease, !response.paragraphs.isEmpty {
                    Button("Draft a lesson from this") {
                        let paragraphs = response.paragraphs
                        var sources: [URL] = []
                        for url in paragraphs.flatMap(\.sourceURLs) where !sources.contains(url) {
                            sources.append(url)
                        }
                        let text = ([response.notice].compactMap { $0 } + paragraphs.map(\.plainText))
                            .joined(separator: "\n\n")
                        lessonDraft = CoachLessonDraft(
                            text: text, source: sources.map(\.absoluteString).joined(separator: "\n"), release: release
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func underlinedLinks(in text: AttributedString) -> AttributedString {
        var rendered = text
        for run in text.runs where run.link != nil {
            rendered[run.range].swiftUI.underlineStyle = .single
        }
        return rendered
    }

    private func usageCaption(_ response: OpenAICoachResearch.Response) -> String {
        let tokens = (response.usage?.totalTokens).map { "\($0.formatted()) tokens" } ?? "Tokens unavailable"
        let actions = response.webActions == 1 ? "1 web action" : "\(response.webActions) web actions"
        return "\(tokens) · \(actions) · See OpenAI usage in Beta for estimated costs."
    }
}

struct CoachLessonDraft {
    let text: String
    let source: String
    let release: CoachGameCatalog.GameRelease
}

struct CoachLessonsPanel: View {
    var draft: CoachLessonDraft?
    var onFinish: (() -> Void)?
    @EnvironmentObject private var state: AppState
    @State private var text = ""
    @State private var source = ""
    @State private var editing: CoachLesson?
    @State private var scopeRelease: CoachGameCatalog.GameRelease?
    @State private var scopeCharacter: String?
    @State private var allCharacters = false
    @State private var pendingDeletion: CoachLesson?
    @State private var confirmation = false
    @State private var feedback: String?
    @State private var draftSaved = false

    var body: some View {
        let service = state.aiService
        VStack(alignment: .leading, spacing: 10) {
            Text("Lessons are stored on this Mac. On matching builds, the Coach sends relevant lesson text and source fields to your selected AI provider.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let loadError = service.lessonLoadError {
                Text(loadError).font(.callout).foregroundStyle(.orange)
                Button("Reload lessons") { service.loadLessons() }
            } else if draftSaved {
                HStack {
                    Text("Lesson saved.").font(.callout)
                    Button("Done") { onFinish?() }
                }
            } else {
                editor
                if draft == nil {
                    if service.savedLessons.isEmpty {
                        Text("No saved lessons yet.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(service.savedLessons) { lesson in
                        lessonRow(lesson)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            updateScope()
            service.loadLessons()
            if let draft {
                text = draft.text
                source = draft.source
                allCharacters = true
            }
        }
        .onChange(of: service.liveSnapshot?.inProgress) { _ in
            if editing == nil, text.isEmpty { updateScope() }
        }
        .onChange(of: service.liveSnapshot?.character) { _ in
            if editing == nil, text.isEmpty { updateScope() }
        }
        .confirmationDialog("Delete this lesson?", isPresented: $confirmation, titleVisibility: .visible) {
            Button("Delete lesson", role: .destructive) {
                guard let lesson = pendingDeletion else { return }
                do {
                    try service.deleteLesson(id: lesson.id)
                    if editing?.id == lesson.id { resetEditor() }
                    feedback = "Lesson deleted."
                } catch {
                    feedback = error.localizedDescription
                }
            }
        } message: {
            Text(pendingDeletion?.text ?? "")
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(editing == nil ? "New lesson" : "Edit lesson").font(.callout.weight(.semibold))
            if let version = editing?.version ?? scopeRelease?.version {
                let character = editing == nil ? (allCharacters ? nil : scopeCharacter) : editing?.character
                Text(scopeLabel(version: version, character: character))
                    .font(.footnote).foregroundStyle(.secondary)
                if editing == nil, scopeCharacter != nil {
                    Toggle("Use for all characters", isOn: $allCharacters).controlSize(.small)
                }
            } else {
                Text("Launch Slay the Spire 2 to identify the patch before adding a lesson.")
                    .font(.footnote).foregroundStyle(.orange)
                Button("Check game build", action: updateScope)
                    .controlSize(.small)
            }
            TextField("What should the Coach remember?", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
            TextField("Source links or run reference (optional)", text: $source, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
            if text.count > CoachLessonStore.textLimit || source.count > CoachLessonStore.sourceLimit {
                Text("The lesson can have up to \(CoachLessonStore.textLimit) characters and its sources up to \(CoachLessonStore.sourceLimit). Edit the draft before saving.")
                    .font(.footnote).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Save lesson", action: save)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (scopeRelease == nil && editing == nil) ||
                              text.count > CoachLessonStore.textLimit || source.count > CoachLessonStore.sourceLimit)
                if editing != nil || draft != nil {
                    Button("Cancel", role: .cancel) {
                        if let onFinish { onFinish() }
                        else { resetEditor() }
                    }
                }
                if let feedback {
                    Text(feedback).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func lessonRow(_ lesson: CoachLesson) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider()
            Text(lesson.text).font(.callout).textSelection(.enabled)
            Text(scopeLabel(version: lesson.version, character: lesson.character))
                .font(.footnote).foregroundStyle(.secondary)
            if let source = lesson.source {
                Text(source).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button("Edit") {
                    editing = lesson
                    text = lesson.text
                    source = lesson.source ?? ""
                    feedback = nil
                }
                .accessibilityLabel("Edit lesson")
                Button("Delete", role: .destructive) {
                    pendingDeletion = lesson
                    confirmation = true
                }
                .accessibilityLabel("Delete lesson")
            }
            .controlSize(.small)
        }
    }

    private func scopeLabel(version: String, character: String?) -> String {
        "\(version) · \(character?.capitalized ?? "All characters")"
    }

    private func updateScope() {
        let scope = state.aiService.lessonScope
        scopeRelease = draft?.release ?? scope.release
        scopeCharacter = scope.character
    }

    private func resetEditor() {
        editing = nil
        text = ""
        source = ""
        feedback = nil
        allCharacters = false
        updateScope()
    }

    private func save() {
        do {
            try state.aiService.saveLesson(
                text: text, source: source, release: scopeRelease,
                character: allCharacters ? nil : scopeCharacter, editing: editing?.id
            )
            if draft != nil { draftSaved = true }
            else {
                resetEditor()
                feedback = "Lesson saved."
            }
        } catch {
            feedback = error.localizedDescription
        }
    }
}
