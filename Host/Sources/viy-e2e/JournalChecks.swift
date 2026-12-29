import Foundation
import ViyCore
import ViyProtocol

/// What a client does in a VM is in its journal, with the times and without the value of an account, also after the VM is deleted.
func journalChecks(_ home: Home, _ image: String) throws {
    let name = LiveVM.name("journal", image)
    try withVM(LiveVM(home: home, image: image, name: name)) { vm in
        try vm.start(); try vm.waitDesktop(); try vm.open("TextEdit")
        try vm.input(.key("cmd+n"), .wait(ms: 800), .type("journal"), .key("cmd+w"), .wait(ms: 800), .key("cmd+delete"))
        _ = try vm.screenshot()
        try vm.stop()
    }
    guard let f = home.journals(of: name).first else { throw Failure("no journal of \(name)") }
    let all = try f.entries()
    for e in all { print("  " + e.line()) }
    guard f.head.image == image, f.head.vm == name else { throw Failure("the head is wrong: \(f.head)") }
    guard all.contains(where: { $0.action == "vm.input" && $0.words.contains("type \"journal\"") && $0.seconds > 0.5 }) else { throw Failure("the typed text is not in the journal") }
    guard all.contains(where: { $0.action == "vm.screenshot" }), !all.contains(where: { $0.action == "vm.state" }) else { throw Failure("the wrong requests are kept") }
    guard all.last?.action == "end" else { throw Failure("the end is missing") }
}
