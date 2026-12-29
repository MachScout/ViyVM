import ViyProtocol

/// What a step of a UI test needs besides the VM: the same for ViyTest, and for viytest in Python, which asks with `viy test-machine ask`.
extension ViyError.Code {
    /// Why a step of a test did not work, told in whole sentences. Each library makes an error of its own of it.
    package static let testStep = Self(rawValue: "test_step")
}
