import AppKit
import Observation
import SwiftUI
import ViyCore

/// Questions of agents that wait for the person. Every program of ViyVM can show them: they lie in files.
@MainActor @Observable final class Questions {
    /// Those of the whole program. They are looked for while it runs, also when its window is closed.
    static let shared = Questions()
    private(set) var open: [Question] = []
    @ObservationIgnored private var panel: QuestionPanel?
    @ObservationIgnored private var watching: Task<Void, Never>?

    init(_ open: [Question] = []) { self.open = open }

    func watch() {
        guard watching == nil else { return }
        watching = Task { while !Task.isCancelled { await refresh(); try? await Task.sleep(for: .milliseconds(700)) } }
    }

    private func refresh() async {
        let now = (try? await blocking { QuestionBox(Home.current()).open() }) ?? []
        guard now != open else { return }
        let new = now.contains { q in !open.contains { $0.id == q.id } }
        open = now
        // The Dock tells it too, for who has the windows covered.
        NSApp.dockTile.badgeLabel = now.isEmpty ? nil : "\(now.count)"
        if new, !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        if panel == nil {
            panel = QuestionPanel()
            panel!.onAnswer = { [weak self] id, a in self?.answer(id, a) }
        }
        // Where the VM runs it has a window of its own for them.
        panel!.update(now.filter { !$0.shown })
    }

    func answer(_ id: UUID, _ a: Question.Answer) {
        QuestionBox(Home.current()).answer(id, a)
        Task { await refresh() }
    }
}

/// A question in the main window.
struct QuestionBar: View {
    var question: Question
    var answer: (Question.Answer) -> Void
    private var longer: [Question.Answer] { question.choices.filter { $0 == .run || $0 == .always } }

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(question.title).fixedSize(horizontal: false, vertical: true)
                // All of it can be read: who sees only the beginning does not know what is allowed.
                ViewThatFits(in: .vertical) { details; ScrollView { details } }.frame(maxHeight: 90)
                if let s = question.scope { Text(s).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            Button(question.button(.no)) { answer(.no) }
            if !longer.isEmpty {
                Menu(tr("Allow Longer")) { ForEach(longer, id: \.self) { a in Button(question.button(a)) { answer(a) } } }.fixedSize()
            }
            Button(question.button(.once)) { answer(.once) }
        }
        .controlSize(.small).padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
    }
    private var details: some View { Text(question.details).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
}
