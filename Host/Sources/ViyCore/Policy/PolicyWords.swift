import Foundation
import ViyProtocol

// MARK: For agents and the command line, in English

extension PolicyKind {
    /// What the rule is about, for the list of `viy policy`.
    public var meaning: String {
        switch self {
        case .input: "mouse, keyboard and elements in the VM"
        case .commands: "commands as the user of the VM"
        case .root: "commands as root"
        case .files: "files of this Mac: copies to and from the VM, films, pictures"
        case .builds: "building Xcode projects, which runs their scripts on this Mac"
        case .accounts: "typing accounts of ViyVM"
        case .network: "slowing, blocking and recording the network"
        case .permissions: "giving applications in the VM permissions of macOS"
        case .system: "updates, settings and guest tools of the VM"
        case .power: "starting, pausing, stopping, saving"
        case .delete: "deleting the VM or its saved state"
        case .make: "making new VMs"
        }
    }
    /// After "Agents are not allowed to".
    fileprivate var act: String {
        switch self {
        case .input: "use the mouse, the keyboard and the elements"
        case .commands: "run commands"
        case .root: "run commands as root"
        case .files: "use this file of the Mac"
        case .builds: "build projects on this Mac"
        case .accounts: "type this account"
        case .network: "control the network"
        case .permissions: "give applications permissions"
        case .system: "change the system of the VM"
        case .power: "start, pause, stop or save the VM"
        case .delete: "delete the VM or its saved state"
        case .make: "make new VMs"
        }
    }
}

/// Why something was not done. An agent reads it, so it also says what not to try.
public enum PolicyErrors {
    private static let noOtherWay = "Don't try the same in another way, for example by typing it into Terminal or by using another VM."

    public static func denied(_ kind: PolicyKind, vm: String?, _ details: String = "", folders: [String] = []) -> ViyError {
        let place = vm.map { " in \"\($0)\"" } ?? "", allowed = kind == .files && !folders.isEmpty ? " Allowed are files in: \(folders.joined(separator: ", "))." : ""
        return ViyError(.notAllowed, "Agents are not allowed to \(kind.act)\(place), by a rule of the user. Nothing was done.\(said(details))\(allowed)",
                        hint: "\(noOtherWay) Go on without it, or tell the user what you need and why: only they can change the rule.")
    }
    public static func ownFiles(_ path: String) -> ViyError {
        ViyError(.notAllowed, "\(path) holds files of ViyVM itself, which no tool may change. Nothing was done.", hint: "Choose another folder. Films and pictures may go into the folder recordings of ViyVM.")
    }

    public static func moved(_ path: String) -> ViyError {
        ViyError(.notAllowed, "\(path) leads somewhere else now than when it was allowed. Nothing was done.", hint: "Something put a link in its way. Give the path without links.")
    }

    public enum Silence: Equatable, Sendable { case refused, refusedBefore, nobody(Double), ending, noWindow }
    public static func notApproved(_ why: Silence, _ details: String) -> ViyError {
        let text = switch why {
        case .refused: "The user was asked and said no. Nothing was done."
        case .refusedBefore: "The user has already said no to exactly this, and was not asked again. Nothing was done."
        case .nobody(let s): "The user was asked, and nobody answered in \(Int(s)) seconds. Nothing was done."
        case .ending: "The VM is being switched off, so the question to the user was taken back. Nothing was done."
        case .noWindow: "This needs a yes of the user, and there is no ViyVM.app here that could ask. Nothing was done."
        }
        let hint = switch why {
        case .refused, .refusedBefore: "Don't ask for it again. \(noOtherWay) Go on without it, or talk to the user."
        case .nobody, .noWindow: "\(noOtherWay) Do what does not need it, and tell the user what is waiting for a yes. Questions are shown in a window on the Mac."
        case .ending: "Look at vm_list before you go on."
        }
        return ViyError(.notApproved, text + said(details), hint: hint)
    }
    private static func said(_ d: String) -> String { d.isEmpty ? "" : " It was: \(d.prefix(300))\(d.count > 300 ? "…" : "")" }
}

extension Policy {
    /// As `viy policy` prints them. `newVMs`: with the rule that only they have.
    public func lines(newVMs: Bool) -> [String] {
        func word(_ d: Decision) -> String { switch d { case .allow: "yes"; case .ask: "ask me"; case .deny: "no" } }
        return PolicyKind.allCases.filter { newVMs || $0 != .make }.map { k in
            var text = word(decision(k))
            if k == .files, !folders.isEmpty { text = self[.files] == .allow ? "yes" : "yes in \(folders.joined(separator: ", ")); elsewhere \(text)" }
            if k == .accounts, !accounts.isEmpty { text = accounts.sorted { $0.key < $1.key }.map { "\($0.key): \(word($0.value))" }.joined(separator: ", ") + "; others: \(text)" }
            for (answers, how) in [(always, "always allowed"), (untilStop, "allowed until the VM stops")] {
                let these = answers.filter { $0.kind == k }.sorted().map { $0.what ?? "all" }
                if !these.isEmpty { text += "; \(how) by an answer: \(these.joined(separator: ", "))" }
            }
            return k.rawValue.padding(toLength: 13, withPad: " ", startingAt: 0) + text.padding(toLength: max(10, text.count + 2), withPad: " ", startingAt: 0) + "(\(k.meaning))"
        }
    }
}

// MARK: For the person, in the language of the interface

extension PolicyKind {
    public var title: String {
        switch self {
        case .input: tr("Mouse and keyboard")
        case .commands: tr("Commands")
        case .root: tr("Commands as root")
        case .files: tr("Files of this Mac")
        case .builds: tr("Building on this Mac")
        case .accounts: tr("Accounts")
        case .network: tr("Network control")
        case .permissions: tr("Permissions")
        case .system: tr("Changes of the system")
        case .power: tr("Starting and stopping")
        case .delete: tr("Deleting")
        case .make: tr("Creating machines")
        }
    }
    /// What a person should know about it before choosing.
    public var note: String {
        switch self {
        case .input: tr("Whoever may click and type can do in the machine what a person can, also open Terminal there.")
        case .commands: tr("As the user of the machine.")
        case .root: tr("Never more freely than commands as the user.")
        case .files: tr("Copying to and from the machine, films, pictures.")
        case .builds: tr("Building an Xcode project runs its scripts on this Mac, with your rights.")
        case .accounts: tr("Typing logins and passwords that are saved in ViyVM.")
        case .network: tr("Slowing down, blocking and recording the network of the machine.")
        case .permissions: tr("Accessibility, Full Disk Access and others for applications in the machine.")
        case .system: tr("Updates, settings, guest tools of the machine, and whatever has no rule of its own.")
        case .power: tr("Also pausing it and saving the state.")
        case .delete: tr("The machine or its saved state.")
        case .make: tr("Copies of images and of other machines.")
        }
    }
}

extension Decision {
    public var words: String { switch self { case .allow: tr("Allow"); case .ask: tr("Ask Me"); case .deny: tr("Don't Allow") } }
}

extension Grant {
    /// Which account or file. The rules themselves keep an English word before the path.
    public var words: String? {
        guard kind == .files, let what, let space = what.firstIndex(of: " ") else { return what }
        let path = String(what[what.index(after: space)...])
        return switch what[..<space] {
        case "read": tr("Read %1", path)
        case "write": tr("Write %1", path)
        case "replace": tr("Replace %1", path)
        default: what
        }
    }
}

extension Policy.Preset {
    public var words: String { switch self { case .open: tr("Everything Is Allowed"); case .careful: tr("Careful"); case .looking: tr("Only Looking") } }
}

extension Question {
    /// The name that the program gives itself comes from outside, so it is short and in one line.
    public var who: String {
        let name = program.map { Self.visible($0, limit: 40).replacing("\n", with: " ") } ?? ""
        return name.isEmpty ? tr("An agent (%1)", client) : tr("“%1” (%2)", name, client)
    }
    public var title: String {
        let m = vm ?? far ?? ""
        return switch kind {
        case .input: tr("%1 wants to click and type in “%2”", who, m)
        case .commands: tr("%1 wants to run a command in “%2”", who, m)
        case .root: tr("%1 wants to run a command as root in “%2”", who, m)
        case .files where writes == true: replaces == true ? tr("%1 wants to write to this Mac from “%2”, and may replace what is there", who, m) : tr("%1 wants to write to this Mac from “%2”", who, m)
        case .files: tr("%1 wants to take a file of this Mac into “%2”", who, m)
        case .builds: tr("%1 wants to build a project on this Mac for “%2”", who, m)
        case .accounts: tr("%1 wants to type an account in “%2”", who, m)
        case .network: tr("%1 wants to control the network of “%2”", who, m)
        case .permissions: tr("%1 wants to give an application in “%2” a permission", who, m)
        case .system: tr("%1 wants to change the system of “%2”", who, m)
        case .power: tr("%1 wants to start, pause, stop or save “%2”", who, m)
        case .delete: tr("%1 wants to delete the machine “%2” or its saved state", who, m)
        case .make: tr("%1 wants to create a machine", who)
        }
    }
    /// What an answer for longer than once would open: more than what is asked for now.
    public var scope: String? {
        guard choices.contains(.run) || choices.contains(.always) else { return nil }
        return switch kind {
        case .input: tr("For longer than once this allows every click and every text, not only these.")
        case .commands, .root: tr("For longer than once this allows every such command, not only this one.")
        case .files: tr("For longer than once this allows only the same file or folder.")
        case .builds: tr("For longer than once this allows building this project, whatever is in it by then.")
        case .accounts: tr("For longer than once this allows typing this account only in the same application and, in a browser, on the same site.")
        default: tr("For longer than once this allows everything of this kind.")
        }
    }
    public func button(_ a: Answer) -> String {
        switch a {
        case .once: tr("Allow Once")
        case .run: vm == nil || kind == .power ? tr("While This Agent Works") : tr("Until the Machine Stops")
        case .always: vm == nil ? tr("Always") : tr("Always for This Machine")
        case .no: tr("Don't Allow")
        }
    }
}
