import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// Setup Assistant with the recipe, in a clone of a machine that has never been started. With VIY_KEEP=1 the VM stays when
/// it fails, and the next run goes on from its screen: that is how a recipe is written.
func firstStart(_ home: Home, _ image: String, recipe: URL?) throws {
    let name = "test-first-start", folder = try home.bundleURL(.vms, name)
    let major = try major(home, image)
    guard recipe != nil || major != nil else { throw Failure("which macOS is in \(image)? Give a recipe") }
    let recipe = try recipe.map { try Recipe(json: Data(contentsOf: $0)) } ?? Recipe.setup(major: major!)
    func go(_ vm: GuestDriver) throws {
        let began = Date()
        func say(_ t: String) { print(String(format: "[%6.1f] ", Date().timeIntervalSince(began)) + t) }
        try RecipeRunner(recipe: recipe, account: testAccount(home), note: say).run(on: vm) { vm.menu(of: "Finder", in: $0) != nil }
        say("desktop")
    }
    if ProcessInfo.processInfo.environment["VIY_KEEP"] == "1", home.names(.vms).contains(name), VMLock.isHeld(folder) {
        let vm = GuestDriver(home: home, name: name, program: LiveVM.viy)
        try vm.connect(); return try go(vm)
    }
    try withVM(LiveVM(home: home, image: image, name: name) { $0.config.display = (1280, 800) }) { vm in
        try vm.start(); try go(vm); try vm.waitDesktop(); sleep(10); try vm.stop()
    }
}
