import Foundation
import ViyCore
import ViyProtocol

/// Who may be the guest tools: first with those of the image, which may be older, then with those of this build, while a program of the
/// ordinary user calls the runner, the daemon and its service. For an image whose guest tools have proven themselves already the first part is left out.
@Sendable func linkChecks(_ home: Home, _ image: String) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "viy-link-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "caller.c"), caller = folder.appending(path: "caller")
    try Data(callerSource.utf8).write(to: source)
    _ = try MacReadings.output("/usr/bin/clang", ["-mmacosx-version-min=13.0", "-fblocks", "-o", caller.path, source.path], limit: 60)

    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("link", image))) { vm in
        func parts() throws -> [String: Bool] { try vm.status().guest.mapValues { $0.proven == true } }
        func call(_ what: String...) throws -> String { (try vm.client.call("vm.exec", ["command": ["/tmp/caller"] + what], timeout: 60).result.decode() as Ran).output.trimmingCharacters(in: .whitespacesAndNewlines) }
        func expect(_ what: String, _ answer: String, _ fits: Bool) throws { vm.log("\(what): \(answer)"); guard fits else { throw Failure("\(what): \(answer)") } }

        try vm.start(waitForGuest: true); try vm.waitDesktop()
        func booted() throws -> String { try vm.exec("/usr/sbin/sysctl", "-n", "kern.boottime").output }
        _ = try vm.until("both parts", 15) { try parts().count == 2 ? true : nil }
        if try home.open(.vms, vm.name).meta.provenTools != true {
            guard try parts() == ["root": false, "session": false] else { throw Failure("\(try parts())") }
            vm.log("older guest tools work, unproven")
            try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
        }
        _ = try vm.until("both parts proven", 40) { try parts() == ["root": true, "session": true] ? true : nil }
        guard try home.open(.vms, vm.name).meta.provenTools == true else { throw Failure("not written down") }
        _ = try vm.client.call("vm.copy", CopyRequest(direction: .toVM, hostPath: caller.path, vmPath: "/tmp/caller", replace: true), timeout: 60)

        let boot = try booted(), cursor = try vm.events().cursor
        for role in ["root", "session"] {
            let new = try call("hello", role, "link.dialed.v1"), old = try call("hello", role, "none")
            try expect("\(role), as guest tools of today", new, new.contains("link_dialed"))
            try expect("\(role), as older ones", old, old.contains("tools_outdated"))
        }
        // Nobody may listen at such a port while the links are there.
        for cid in ["1", "2", "3"] { let a = String(try call("dial", cid).split(separator: "\n").last ?? ""); try expect("dialing the daemon from inside, address \(cid)", a, !a.contains("hello") && a.contains("nothing")) }
        let port = try call("listen"); try expect("listening at its port", port, port.contains("Permission denied"))
        let asked = try call("ask"); try expect("asking its service", asked, asked.contains("nothing"))
        // Nothing of that has disturbed the real ones, or macOS there.
        guard try booted() == boot else { throw Failure("macOS there has started anew") }
        let lost = try vm.events(since: cursor, [.guestDisconnected, .guestConnected]).events
        guard lost.isEmpty, try parts() == ["root": true, "session": true] else { throw Failure("the links have changed: \(lost)") }

        // Each part comes back by itself, proven, and after a start too.
        do {
            let what = "ViyGuestTools"
            _ = try vm.exec("/usr/bin/killall", what)
            _ = try vm.until("\(what) left", 10) { try parts().count == 1 ? true : nil }
            _ = try vm.until("\(what) back", 20) { try parts() == ["root": true, "session": true] ? true : nil }
        }
        try vm.stop()
        try vm.start(waitForGuest: true)
        _ = try vm.until("both parts proven after a start", 15) { try parts() == ["root": true, "session": true] ? true : nil }
    }
}

private let callerSource = #"""
#include <arpa/inet.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/vsock.h>
#include <unistd.h>
#include <xpc/xpc.h>
static int dial(unsigned cid, unsigned port) {
    int f = socket(AF_VSOCK, SOCK_STREAM, 0); struct sockaddr_vm a = {0}; struct timeval t = {4, 0};
    setsockopt(f, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t);
    a.svm_len = sizeof a; a.svm_family = AF_VSOCK; a.svm_cid = cid; a.svm_port = port;
    if (connect(f, (void *)&a, sizeof a)) { printf("nothing, connect: %s\n", strerror(errno)); return -1; }
    return f;
}
static void say(int f, const char *s) { unsigned char h[5] = {0}; unsigned n = htonl(strlen(s)); memcpy(h, &n, 4); write(f, h, 5); write(f, s, strlen(s)); }
static void hear(int f) { char b[4096]; ssize_t n = read(f, b, sizeof b - 1); if (n <= 5) { printf("nothing, read %zd\n", n); return; } b[n] = 0; printf("%s\n", b + 5); }
int main(int c, char **v) {
    char s[500];
    if (!strcmp(v[1], "hello")) {
        int f = dial(2, 51900); if (f < 0) return 0;
        snprintf(s, sizeof s, "{\"kind\":\"hello\",\"proto\":1,\"role\":\"%s\",\"version\":\"9\",\"port\":700,\"capabilities\":[\"%s\"]}", v[2], v[3]); say(f, s); hear(f);
    } else if (!strcmp(v[1], "dial")) {
        int f = -1; for (int p = 700; p < 732 && f < 0; p++) f = dial(atoi(v[2]), p);
        if (f < 0) return 0;
        say(f, "{\"kind\":\"request\",\"id\":0,\"method\":\"link.open\",\"params\":\"root\"}"); hear(f);
    } else if (!strcmp(v[1], "listen")) {
        int f = socket(AF_VSOCK, SOCK_STREAM, 0); struct sockaddr_vm a = {0};
        a.svm_len = sizeof a; a.svm_family = AF_VSOCK; a.svm_cid = VMADDR_CID_ANY; a.svm_port = 700;
        printf("%s\n", bind(f, (void *)&a, sizeof a) ? strerror(errno) : "listens");
    } else {
        xpc_connection_t x = xpc_connection_create_mach_service("com.machscout.viyvm.guest-link", NULL, XPC_CONNECTION_MACH_SERVICE_PRIVILEGED);
        xpc_connection_set_event_handler(x, ^(xpc_object_t e) {}); xpc_connection_resume(x);
        dispatch_semaphore_t d = dispatch_semaphore_create(0);
        xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0); xpc_dictionary_set_bool(m, "waits", 1);
        xpc_connection_send_message_with_reply(x, m, dispatch_get_global_queue(0, 0), ^(xpc_object_t r) {
            printf("%s\n", xpc_get_type(r) == XPC_TYPE_DICTIONARY && xpc_dictionary_dup_fd(r, "link") >= 0 ? "a link" : "nothing, refused"); dispatch_semaphore_signal(d); });
        // The daemon only gives when the runner dials, so it is asked to.
        sleep(1); int f = dial(2, 51900); if (f >= 0) { say(f, "{\"kind\":\"hello\",\"proto\":1,\"role\":\"session\",\"version\":\"9\",\"port\":700,\"capabilities\":[\"link.dialed.v1\"]}"); }
        if (dispatch_semaphore_wait(d, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) printf("nothing in 5 s\n");
    }
    return 0;
}
"""#
