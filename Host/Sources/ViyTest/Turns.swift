import Testing
import ViyCore

extension VM {
    /// For `viy test`: this test has the machine from now on, or not any more.
    func turn(of test: Test, ends: Bool) { TestTurn(test: "\(test.id)", vm: name, image: image, ends: ends).tell() }
}
