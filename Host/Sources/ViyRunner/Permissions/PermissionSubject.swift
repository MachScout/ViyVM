import Foundation
import ViyCore
import ViyProtocol

/// The application or system extension that a permission is for, as the VM has it.
struct PermissionSubject: Equatable {
    var id: String
    /// How System Settings may call it, the likeliest first.
    var names: [String]
    var path: String
    /// Of the application, also when it was asked for an extension; as macOS writes it into its questions.
    var app: String
    /// Identifiers of the extensions that count for it.
    var extensions: [String]
    var isExtension: Bool
    var name: String { names[0] }

    private struct Found: Decodable { var name, path: String; var inside: [String]; var isExtension: Bool; var twins: [String]? }
    private static let ending = ".systemextension"
    /// An extension is no application, so macOS does not find it by its identifier; the application around it is looked for.
    /// For tests: after the identifier the path of its application and the folders to look in, so that nothing hangs on what this Mac knows.
    static let script = """
    ObjC.import("AppKit");
    function run(a) {
      const files = $.NSFileManager.defaultManager, place = "/Contents/Library/SystemExtensions";
      const list = p => { const l = files.contentsOfDirectoryAtPathError(p, $()); return l.isNil() ? [] : ObjC.deepUnwrap(l); };
      const dirs = a.length > 1 ? a.slice(2) : ["/Applications", files.homeDirectoryForCurrentUser.path.js + "/Applications"], shown = p => files.displayNameAtPath(p).js;
      // Safari in /Applications is a link to the one on a volume of its own (Cryptex), and macOS names the place there: one application.
      const real = p => $(p).stringByResolvingSymlinksInPath.js;
      const twins = path => dirs.flatMap(d => list(d).filter(n => n.endsWith(".app")).map(n => d + "/" + n)).filter(p => real(p) != real(path) && shown(p) == shown(path));
      const told = (path, own) => JSON.stringify({ twins: twins(path), name: files.displayNameAtPath(path).js, path: path, inside: list(path + place).filter(n => n.endsWith("\(ending)")), isExtension: own });
      if (a.length > 1) return told(a[1], false);
      const u = $.NSWorkspace.sharedWorkspace.URLForApplicationWithBundleIdentifier(a[0]);
      if (!u.isNil() && !u.path.js.endsWith("\(ending)")) return told(u.path.js, false);
      for (const dir of dirs)
        for (const n of list(dir)) if (n.endsWith(".app") && list(dir + "/" + n + place).includes(a[0] + "\(ending)")) return told(dir + "/" + n, true);
      return "";
    }
    """

    @MainActor static func find(_ id: String, _ run: SettingsRun) async throws -> PermissionSubject {
        guard id.range(of: "^[A-Za-z0-9._-]{1,200}$", options: .regularExpression) != nil else { throw ViyError(.badRequest, "\"\(id)\" is not a bundle identifier.", hint: "For example com.example.MyApp, as in CFBundleIdentifier of its Info.plist.") }
        // Right after it was installed macOS may not know it yet.
        for n in 0..<3 {
            if n > 0 {
                _ = try await run.desk.run(["/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", "-f", "-R", "/Applications"])
                try await run.pause(Double(n))
            }
            let r = try await run.desk.run(["/usr/bin/osascript", "-l", "JavaScript", "-e", script, id])
            guard let f = try? JSONDecoder().decode(Found.self, from: Data(r.output.utf8)) else { continue }
            let app = f.name.hasSuffix(".app") ? String(f.name.dropLast(4)) : f.name, inside = f.inside.map { String($0.dropLast(ending.count)) }
            // Lists and questions of macOS show nothing but the name.
            if let twin = f.twins?.first { throw ViyError(.badRequest, "\(f.path) and \(twin) are both called \(app), and System Settings does not tell them apart. Nothing was done.", hint: "Remove or rename the other one, then call this again.") }
            guard f.isExtension else { return .init(id: id, names: [app], path: f.path, app: app, extensions: inside, isExtension: false) }
            // Its own name is known to macOS once it was asked for; before that only the file has one.
            let known = try await SystemExtensionList.read(run).items.filter { $0.id == id }.map(\.name)
            var names: [String] = []
            for n in known + [id, id + ending] where !n.isEmpty && !names.contains(n) { names.append(n) }
            return .init(id: id, names: names, path: "\(f.path)/Contents/Library/SystemExtensions/\(id)\(ending)", app: app, extensions: [id], isExtension: true)
        }
        throw ViyError(.badRequest, "There is no application or system extension \(id) in the VM.", hint: "Install it first. What is not in /Applications is known to macOS after it was opened once.")
    }
}
