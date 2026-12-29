import Foundation
import Testing
import ViyCore

extension Trait where Self == ConditionTrait {
    /// Only for these versions of macOS: `.macOS(27...)`, `.macOS(13...14)`. On others the test is skipped and shown as such.
    /// The version comes from the description of the image of `.vm(…)`; no machine is started for it.
    public static func macOS(_ versions: some RangeExpression<Int> & Sendable) -> ConditionTrait {
        .enabled("not for this version of macOS") {
            guard let test = Test.current, let vm = test.vmTrait else { throw VMTestError(message: ".macOS(…) needs .vm(…) on the same test or suite.") }
            return versions.contains(try vm.spec.image.os(.current(), Host.desk()).major)
        }
    }
}
