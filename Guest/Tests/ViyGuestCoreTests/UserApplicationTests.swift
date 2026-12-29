import Testing
@testable import ViyGuestCore

@Suite struct UserApplicationTests {
    @Test(arguments: ["/Applications/LuLu.app", "/Users/a/Downloads/Tool.app/", "/Applications/Suite.app/Contents/Library/LoginItems/Agent.app", "/private/tmp/Probe.app"])
    func menuBarApplicationsCount(_ path: String) { #expect(UserApplication.countsWithoutDock(path)) }

    @Test(arguments: [nil, "/System/Library/CoreServices/ControlCenter.app", "/System/Library/CoreServices/Spotlight.app", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
                      "/Library/Apple/System/Library/CoreServices/X.app", "/usr/libexec/helper", "/Applications/A.app/Contents/XPCServices/S.xpc",
                      "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app"])
    func partsOfMacOSAndHelpersDoNot(_ path: String?) { #expect(!UserApplication.countsWithoutDock(path)) }

    @Test func toolsOfTheUserAreNotOfMacOS() {
        #expect(!UserApplication.isOfMacOS("/usr/local/bin/tool") && !UserApplication.isOfMacOS("/Users/a/tool") && UserApplication.isOfMacOS("/usr/libexec/x") && UserApplication.isOfMacOS("/bin/zsh"))
    }
}
