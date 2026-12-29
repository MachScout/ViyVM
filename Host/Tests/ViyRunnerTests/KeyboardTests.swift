import Testing
import ViyProtocol
@testable import ViyRunner

private let german = KeyboardLayout(id: "com.apple.keylayout.German", name: "German",
                                    keys: ["z": [16], "y": [6], "Z": [16 | 0x100], "ö": [41], "@": [37 | 0x200], "/": [26 | 0x100], "ê": [33, 14], "a": [0]], command: ["z": [16], "a": [0]])
private let ukrainian = KeyboardLayout(id: "com.apple.keylayout.Ukrainian", name: "Ukrainian", keys: ["\u{444}": [0], "\u{44f}": [6]], command: ["a": [0], "z": [6], "v": [9]])

private func pressed(_ s: [InputStep]) -> [UInt16] { s.compactMap { if case .key(let c, true, _) = $0 { c } else { nil } } }
private func held(_ s: [InputStep]) -> [UInt16] { s.compactMap { if case .modifier(let c, let f) = $0, f != 0 { c } else { nil } } }

@Suite struct KeyboardTests {
    private func plan(_ l: KeyboardLayout) throws -> InputPlan { InputPlan(width: 100, height: 100, naturalScrolling: true, keyboard: try #require(Keyboard(l))) }

    @Test func textGoesThroughTheLayoutOfTheVM() throws {
        let p = try plan(german)
        #expect(pressed(try p.steps([.type("zyö")])) == [16, 6, 41])
        #expect(pressed(try p.steps([.type("ê")])) == [33, 14], "a dead key first")
        let at = try p.steps([.type("@")])
        #expect(pressed(at) == [37] && held(at) == [58])
        #expect(pressed(try p.steps([.type(" \n\t")])) == [49, 36, 48])
        #expect(pressed(try plan(ukrainian).steps([.type("\u{444}\u{44f}")])) == [0, 6])
    }

    @Test func shortcutsToo() throws {
        #expect(pressed(try plan(german).steps([.key("cmd+z")])) == [16])
        let slash = try plan(german).steps([.key("cmd+/")])
        #expect(pressed(slash) == [26] && Set(held(slash)) == [55, 56])
        #expect(pressed(try plan(ukrainian).steps([.key("cmd+v"), .key("ctrl+a"), .key("return")])) == [9, 0, 36])
    }

    @Test func whatTheLayoutDoesNotHaveIsRefusedWithItsName() throws {
        #expect { try plan(ukrainian).steps([.type("\u{444}a")]) } throws: {
            let e = $0 as? ViyError
            return e?.code == .unmappedCharacter && e!.message.contains("layout Ukrainian") && e!.message.contains(": a. Nothing was typed") && e!.hint?.contains("paste") == true
        }
        #expect { try plan(ukrainian).steps([.key("a")]) } throws: { ($0 as? ViyError)?.message.contains("Ukrainian") == true }
        #expect { try InputPlan(width: 1, height: 1, naturalScrolling: true).steps([.type("ö")]) } throws: { ($0 as? ViyError)?.message.contains("Not on the US keyboard: ö") == true }
    }

    /// It comes from the VM.
    @Test func nonsenseInAnAnswerIsLeftOut() {
        #expect(Keyboard(KeyboardLayout(id: "x", name: "X")) == nil && Keyboard(KeyboardLayout(id: "x", name: "X", keys: ["a": [-1], "b": [5000], "cc": [1], "d": []])) == nil)
        let k = Keyboard(KeyboardLayout(id: "x", name: String(repeating: "n", count: 500), keys: ["a": [1], "b": [1, 2, 3]]))
        #expect(k?.keys(for: "a")?.count == 1 && k?.keys(for: "b") == nil && k?.name.count == 80)
    }

    @MainActor private func run(_ w: WaitTests.World, _ first: Keyboard, _ a: InputAction...) async throws -> (InputResult, [UInt16]) {
        let sent = InputRunTests.Sent()
        let r = try await InputRun(plan: InputPlan(width: 100, height: 100, naturalScrolling: true, keyboard: first), source: w, send: { sent.steps += $0 }, interval: 0.02).run(a)
        return (r, pressed(sent.steps))
    }

    /// Each text goes by the layout that is there when its turn comes.
    @Test @MainActor func aLayoutThatChangesOnTheWayIsFollowed() async throws {
        let w = WaitTests.World(), g = try #require(Keyboard(german)), u = try #require(Keyboard(ukrainian))
        w.keyboards = [.us, g]
        let (r, keys) = try await run(w, .us, .key("ctrl+space"), .type("z"))
        #expect(keys == [49, 16] && r.steps == nil)
        // The first layout has not the letter that comes later, and the last one not what was typed before.
        w.keyboards = [g, g, u]
        #expect(try await run(w, .us, .type("z"), .key("ctrl+space"), .type("\u{444}"), .key("return")).1 == [16, 49, 0, 36])
        // A shortcut that is not enough: what was done before is told.
        w.keyboards = [g]
        await #expect { try await run(w, .us, .key("ctrl+space"), .type("\u{444}")) } throws: { ($0 as? ViyError)?.message.contains("Action 1 is done") == true && ($0 as? ViyError)?.message.contains("German") == true }
    }

    @Test @MainActor func whatIsSurelyNotThereIsRefusedBeforeAnythingIsDone() async throws {
        for (k, list) in [(try #require(Keyboard(german)), [InputAction.type("z"), .wait(ms: 0), .type("\u{444}")]), (.us, [.click(x: 1, y: 1), .key("ctrl+space"), .type("\u{444}")])] {
            let w = WaitTests.World(), sent = InputRunTests.Sent(); w.keyboards = [k]
            let run = InputRun(plan: InputPlan(width: 100, height: 100, naturalScrolling: true), source: w, send: { sent.steps += $0 })
            await #expect { try await run.run(list) } throws: { ($0 as? ViyError)?.code == .unmappedCharacter }
            #expect(sent.steps.isEmpty)
        }
    }

    /// The layout takes its time, and the click that was asked for later may not move the focus before the text.
    @Test @MainActor func aLaterClickDoesNotOvertakeAText() async throws {
        let w = WaitTests.World(), sent = InputRunTests.Sent(), queue = ActionQueue(); w.keyboardTakes = 100
        let run = InputRun(plan: InputPlan(width: 100, height: 100, naturalScrolling: true), source: w, send: { sent.steps += $0 })
        let first = Task { try await run.run([.type("a")], in: queue) }
        await Task.yield()
        _ = try await run.run([.click(x: 1, y: 1)], in: queue); _ = try await first.value
        #expect(pressed(Array(sent.steps.prefix(3))) == [0])
        // Nonsense does not wait for its turn.
        await #expect(throws: ViyError.self) { try await run.run([.key("ctrl+nothing")], in: queue) }
    }

    /// A password too, also one that ViyVM types itself in a list of actions.
    @Test @MainActor func aPasswordGoesThroughTheLayoutOfTheVM() async throws {
        let w = WaitTests.World(), g = try #require(Keyboard(german)); w.keyboards = [g]
        #expect(try await run(w, .us, .secret("zy", field: "password")).1 == [16, 6])
        #expect { try plan(ukrainian).steps([.secret("ab", field: "password")]) } throws: { "\($0)".contains("Ukrainian") && !"\($0)".contains(": a") }
        let d = CredentialTyperTests.Desk(); d.keyboard = g
        #expect(try await d.type("zy").outcome == .typed && d.codes == [0, 16, 6])
        // An accent and its letter are two keys, and the focus may move between them.
        let moved = CredentialTyperTests.Desk(); moved.keyboard = g; moved.moveAfter = 3
        #expect(try await moved.type("ê").outcome == .interrupted && moved.codes == [0, 33])
        d.steps = []
        await #expect { try await d.type("zab") } throws: { ($0 as? ViyError)?.code == .unmappedCharacter && !"\($0)".contains("zab") }
        #expect(d.steps.isEmpty)
    }

    /// Nobody sees that a password was typed with the wrong keys.
    @Test @MainActor func aPasswordIsNotTypedByAGuessedLayout() async throws {
        let d = CredentialTyperTests.Desk(); d.keyboard = .doubtful
        await #expect { try await d.type("ab") } throws: { ($0 as? ViyError)?.code == .timeout }
        #expect(d.steps.isEmpty)
        let w = WaitTests.World(), sent = InputRunTests.Sent(); w.keyboards = [.doubtful]
        let run = InputRun(plan: InputPlan(width: 100, height: 100, naturalScrolling: true), source: w, send: { sent.steps += $0 })
        await #expect { try await run.run([.click(x: 1, y: 1), .secret("ab", field: "password")]) } throws: { ($0 as? ViyError)?.code == .timeout }
        #expect(sent.steps.isEmpty)
        // Asked again, they told it.
        w.keyboards = [.doubtful, .us]
        _ = try await run.run([.secret("ab", field: "password")]); #expect(pressed(sent.steps) == [0, 11])
    }

    @Test @MainActor func whatMayNotBeRightIsTold() async throws {
        let w = WaitTests.World(), (r, keys) = try await run(w, .doubtful, .type("a"), .key("b"))
        #expect(keys == [0, 11] && r.steps?.count == 1 && r.steps?[0].note?.contains("US layout") == true)
        var method = german; method.method = "Hiragana"
        w.keyboards = [try #require(Keyboard(method))]
        #expect(try await run(w, .us, .type("a")).0.steps?[0].note?.contains("Hiragana") == true)
    }
}
