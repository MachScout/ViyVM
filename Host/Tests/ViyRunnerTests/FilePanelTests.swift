import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

/// A panel that behaves as those of macOS do, as far as `choose_file` can see.
@Suite @MainActor struct FilePanelTests {
    @MainActor private final class Panel {
        let world = WaitTests.World(), save: Bool
        var files: Set<String>, chosen: String?, refuses = false, late: String?, nameless = false, keys: [String] = []
        /// How many values get lost, and how many are for a field that is no more.
        var loses = 0, stale = 0
        private(set) var returns = 0
        private(set) var field: String?, place = "/", name = "Untitled"

        init(save: Bool = false, open: Bool = true, files: Set<String> = ["/a/b.json"]) {
            self.save = save; self.files = files
            world.list = ElementList(elements: [])
            world.onAct = { [unowned self] in try set(world.acted.last!) }
            if open { show() }
        }
        func show() {
            let whole = Rect(x: 0, y: 40, width: 600, height: 400), app = AppInfo(pid: 2, name: "TextEdit")
            world.windows = [WindowInfo(id: "w1", app: app, frame: whole, layer: 0)]
            func e(_ depth: Int, _ role: String, _ id: String, _ y: Double, value: String? = nil, states: [String] = []) -> ElementInfo {
                ElementInfo(ref: "r-\(id)", depth: depth, role: role, identifier: id, value: value.map(JSONValue.string), states: states, actions: ["press"], frame: Rect(x: 10, y: y, width: 100, height: 20))
            }
            var all = [ElementInfo(ref: "r-panel", depth: 0, role: "Window", identifier: save ? "save-panel" : "open-panel", frame: whole), e(1, "Button", "OKButton", 400, states: refuses ? ["disabled"] : [])]
            if save { all.append(e(1, "TextField", "saveAsNameTextField", 60, value: name)) }
            // The side bar has a selected row too.
            all.append(e(3, "Row", "side", 300, states: ["selected"]))
            if let field {
                all += [ElementInfo(ref: "r-go", depth: 1, role: "Sheet", identifier: "GoToWindow", frame: whole), e(2, "TextField", "PathTextField", 100, value: field)]
                let near = files.contains(field) ? field : files.first { $0.hasPrefix(field) }
                if let near = late ?? near.map({ world.real($0) }) { all += [e(4, "Row", "row", 140, states: ["selected"]), e(6, "List", nameless ? "row" : near, 140)] }
            }
            world.list.elements = all
        }
        func take(_ steps: [InputStep]) {
            for s in steps {
                switch s {
                case .key(Keymap.characters["g"]!.code, true, let flags) where flags & 0x120000 == 0x120000: field = place
                case .key(53, true, _): keys.append("escape"); field = nil
                case .key(36, true, _):
                    returns += 1
                    if let f = late ?? field, files.contains(f) { place = f; field = nil; onPlace(self) }
                case .mouse(.down, _, 410, _, _): chosen = save ? place + name : place; world.list.elements = []; world.windows = []; return
                default: break
                }
            }
            show()
        }
        private func set(_ r: ElementActionRequest) throws {
            guard r.action == .setValue, let t = r.value?.string else { return }
            if stale > 0 { stale -= 1; throw ViyError(.staleRef, "") }
            if loses > 0 { loses -= 1 } else if r.ref == "r-PathTextField" { field = t } else { name = String(t.prefix(most)) }
            show()
        }
        var most = 1000, onPlace: (Panel) -> Void = { _ in }
    }
    private func run(_ p: Panel, _ a: InputAction...) async throws -> InputResult {
        try await InputRun(plan: InputPlan(width: 1280, height: 800, naturalScrolling: true), source: p.world, send: { if !$0.isEmpty { p.take($0) } }, interval: 0.02, panelStep: 1.5).run(a)
    }
    private func error(_ body: () async throws -> Void) async -> ViyError? { do { try await body(); return nil } catch { return error as? ViyError } }

    @Test func thePathIsGivenAndConfirmed() async throws {
        let p = Panel(open: false)
        Task { try? await Task.sleep(for: .milliseconds(100)); p.show() }
        let r = try await run(p, .chooseFile(path: "/a/b.json"))
        #expect(p.chosen == "/a/b.json" && r.lines == ["action 1: the panel took /a/b.json"] && p.world.lent.isEmpty)
    }

    @Test func aPathThatGotLostIsSetAgain() async throws {
        let p = Panel(); p.loses = 1; p.stale = 1
        _ = try await run(p, .chooseFile(path: "/a/b.json"))
        #expect(p.chosen == "/a/b.json" && p.world.acted.count == 3)
        let q = Panel(); q.loses = 9
        #expect(await error { _ = try await run(q, .chooseFile(path: "/a/b.json")) }?.message.contains("did not take the path") == true)
        #expect(q.field == nil && q.keys.last == "escape" && q.returns == 0)
    }

    @Test func otherAlphabetsNeedNoPasteboard() async throws {
        let p = Panel(files: ["/a/Règles.json"]); p.world.old = true
        _ = try await run(p, .chooseFile(path: "/a/Règles.json"))
        #expect(p.chosen == "/a/Règles.json" && p.world.lent.isEmpty)
    }

    @Test func aSavePanelGetsTheFolderAndTheName() async throws {
        let p = Panel(save: true, files: ["/a/"])
        _ = try await run(p, .chooseFile(path: "/a/new.txt"))
        #expect(p.chosen == "/a/new.txt")
    }

    @Test func whatGoesWrongIsTold() async throws {
        #expect(await error { _ = try await run(Panel(open: false), .chooseFile(path: "/a/b.json", ms: 50)) }?.message.contains("no open or save panel") == true)
        let p = Panel(); p.refuses = true; p.show()
        #expect(await error { _ = try await run(p, .chooseFile(path: "/a/b.json")) }?.message.contains("it is disabled") == true)
        for bad in ["b.json", "/a/", "/a\n", ""] { #expect(await error { _ = try await run(Panel(), .chooseFile(path: bad)) }?.code == .badRequest) }
    }

    @Test func aPathThatIsNotThereLeavesNoFieldBehind() async throws {
        let p = Panel(), x = await error { _ = try await run(p, .chooseFile(path: "/a/none"), .key("return")) }
        // It begins like one that is there.
        #expect(await error { _ = try await run(Panel(), .chooseFile(path: "/a/b")) }?.code == .elementNotFound)
        #expect(x?.code == .elementNotFound && x!.message.contains("/a/none") && p.keys.last == "escape" && p.chosen == nil)
    }

    @Test func itIsWrittenLikeTheOthers() throws {
        let a = try JSONDecoder().decode(InputAction.self, from: Data(#"{"action":"choose_file","path":"/a","ms":7}"#.utf8))
        #expect(a == .chooseFile(path: "/a", ms: 7))
        #expect(try JSONDecoder().decode(InputAction.self, from: JSONEncoder().encode(a)) == a)
    }

    @Test func aProposalOfBeforeIsNotTaken() async throws {
        // The list still has the file with the same name that was chosen before.
        let p = Panel(files: ["/a/config.json", "/b/config.json"]); p.late = "/a/config.json"
        let x = await error { _ = try await run(p, .chooseFile(path: "/b/config.json")) }
        #expect(x?.code == .elementNotFound && x!.message.contains("It proposes /a/config.json") && p.returns == 0 && p.field == nil && p.chosen == nil)
        let q = Panel(files: ["/a/config.json", "/b/config.json"]); q.late = "/a/config.json"
        // The right one comes after the second look, however slow the Mac is.
        var looks = 0
        q.world.onRead = { [unowned q] in if q.field == "/b/config.json" { looks += 1; if looks == 2 { q.late = nil; q.show() } } }
        _ = try await run(q, .chooseFile(path: "/b/config.json"))
        #expect(q.chosen == "/b/config.json" && q.returns == 1)
        // A row that does not tell its path.
        let n = Panel(); n.nameless = true
        #expect(await error { _ = try await run(n, .chooseFile(path: "/a/b.json")) }?.code == .elementNotFound && n.returns == 0)
    }

    @Test func linksAndTheHomeFolderAreFollowed() async throws {
        let p = Panel(files: ["/Users/admin/b.json", "/link/b.json"]); p.world.links = ["/link": "/Volumes/x"]
        _ = try await run(p, .chooseFile(path: "~/b.json"))
        #expect(p.chosen == "/Users/admin/b.json")
        p.show()
        _ = try await run(p, .chooseFile(path: "/link/b.json"))
        #expect(p.chosen == "/link/b.json")
        let tmp = PanelPlace(path: "/tmp/A é", real: "/private/tmp/A é")
        #expect(tmp.isAt("/tmp/a \u{65}\u{301}/") && tmp.isAt("/private/tmp/A é") && !tmp.isAt("/tmp") && !tmp.isAt("/b/A é") && !tmp.isAt("/"))
        #expect(PanelPlace(path: "/", real: "/").isAt("/") && !PanelPlace(path: "/private/b", real: "/private/b").isAt("/b"))
    }

    @Test func theScriptFollowsLinks() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viy-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder + "/real", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try FileManager.default.createSymbolicLink(atPath: folder + "/link", withDestinationPath: folder + "/real")
        func ask(_ path: String) throws -> PanelPlace? {
            let p = Process(), out = Pipe()
            p.executableURL = URL(filePath: "/bin/zsh"); p.arguments = ["-fc", PanelPlace.script, "zsh", path]; p.standardOutput = out
            p.environment = ["HOME": folder]
            try p.run(); p.waitUntilExit()
            return PanelPlace(printed: String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        let odd = "/link/a $(b) 'c' *.json"
        for path in ["~" + odd, folder + odd] {
            let p = try #require(try ask(path))
            #expect(p.path == folder + odd && p.real.hasSuffix("/real/a $(b) 'c' *.json"))
        }
        // A link to a file is replaced by the file, one to a folder stays.
        #expect(FileManager.default.createFile(atPath: folder + "/real/x y.txt", contents: nil))
        try FileManager.default.createSymbolicLink(atPath: folder + "/file", withDestinationPath: "link/x y.txt")
        #expect(try ask("~/file")?.path.hasSuffix("/real/x y.txt") == true)
        #expect(try ask("~/link")?.path == folder + "/link")
        #expect(try ask("~/")?.path == folder + "/")
        #expect(PanelPlace(printed: "") == nil && PanelPlace(printed: "a\0b\0") == nil)
    }

    @Test func theNameIsReadBack() async throws {
        let p = Panel(save: true, files: ["/a/"])
        // The first letters get lost again after the folder.
        p.onPlace = { $0.loses = 2 }
        _ = try await run(p, .chooseFile(path: "/a/new.txt"))
        #expect(p.chosen == "/a/new.txt")
        let q = Panel(save: true, files: ["/a/"]); q.most = 3
        let x = await error { _ = try await run(q, .chooseFile(path: "/a/new.txt")) }
        #expect(x?.code == .timeout && x!.message.contains("it has \"new\"") && q.chosen == nil)
    }
}
