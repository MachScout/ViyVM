import Foundation
import Testing

@Suite struct InstallerTests {
    private static let isVM: Bool = {
        var value: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 && value == 1
    }()

    /// Without the rights of root, so a broken check ends at the next line and installs nothing.
    @Test(.disabled(if: isVM || getuid() == 0)) func theInstallerRefusesARealMac() throws {
        let script = URL(filePath: #filePath).appending(path: "../../../Install/install.sh").standardizedFileURL
        let p = Process(), errors = Pipe()
        p.executableURL = URL(filePath: "/bin/bash"); p.arguments = [script.path]; p.standardError = errors
        try p.run()
        let text = String(decoding: try errors.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        p.waitUntilExit()
        #expect(p.terminationStatus == 1 && text.contains("not a virtual machine"))
    }
}
