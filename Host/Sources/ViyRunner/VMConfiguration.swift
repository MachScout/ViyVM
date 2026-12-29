import Virtualization
import ViyCore
import ViyProtocol

extension VMBundle {
    /// The Virtualization configuration of this VM.
    public func configuration(readOnlyDisks: [URL] = [], network relay: VZNetworkDeviceAttachment? = nil, shares forRun: [SharedFolder] = []) throws -> VZVirtualMachineConfiguration {
        func bad(_ what: String) -> ViyError { ViyError(.badVM, "\"\(name)\": \(what).") }
        guard let model = VZMacHardwareModel(dataRepresentation: config.hardwareModel) else { throw bad("the hardware model is not valid") }
        guard model.isSupported else { throw bad("this Mac does not support its hardware model") }
        guard let id = VZMacMachineIdentifier(dataRepresentation: config.machineIdentifier) else { throw bad("the machine identifier is not valid") }
        guard let mac = VZMACAddress(string: config.macAddress) else { throw bad("the MAC address is not valid") }
        for file in [disk, nvram] where !FileManager.default.fileExists(atPath: file.path) { throw bad("\(file.lastPathComponent) is missing") }

        let platform = VZMacPlatformConfiguration()
        platform.hardwareModel = model
        platform.machineIdentifier = id
        platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: nvram)
        let c = VZVirtualMachineConfiguration()
        c.platform = platform
        c.bootLoader = VZMacOSBootLoader()
        c.cpuCount = min(max(config.cpuCount, VZVirtualMachineConfiguration.minimumAllowedCPUCount), VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        c.memorySize = min(max(config.memorySize, VZVirtualMachineConfiguration.minimumAllowedMemorySize), VZVirtualMachineConfiguration.maximumAllowedMemorySize)
        let graphics = VZMacGraphicsDeviceConfiguration()
        let extras = meta.extras ?? VMExtras(), dense = extras.retina == true ? 2 : 1
        // macOS there doubles its points by itself when the pixels are this small.
        graphics.displays = [.init(widthInPixels: config.display.width * dense, heightInPixels: config.display.height * dense, pixelsPerInch: 80 * dense + (dense == 2 ? 60 : 0))]
        // macOS 27 guests draw in HDR through a Metal layer, which can't be read; ScreenCaptureKit would be the only way
        // to see them, and it fails while this Mac's display sleeps. The property is not in the public headers.
        for display in graphics.displays where display.responds(to: NSSelectorFromString("setEnableHDR:")) {
            display.setValue(false, forKey: "enableHDR")
        }
        c.graphicsDevices = [graphics]
        c.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
            url: disk, readOnly: false, cachingMode: .automatic, synchronizationMode: .fsync))]
        for url in readOnlyDisks {
            do { c.storageDevices.append(VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(url: url, readOnly: true))) }
            catch { throw ViyError(.badRequest, "Can't use the disk image \(url.path): \(error.localizedDescription)") }
        }
        let network = VZVirtioNetworkDeviceConfiguration()
        // Switched off it is like a pulled cable: the device stays, so macOS there keeps its settings.
        network.attachment = extras.network == .off ? nil : relay ?? VZNATNetworkDeviceAttachment()
        network.macAddress = mac
        c.networkDevices = [network]
        c.keyboards = [VZMacKeyboardConfiguration()]
        c.pointingDevices = [VZMacTrackpadConfiguration()]
        c.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        // Kept for a later fallback to vsock: the guest sees /dev/cu.virtio, nothing answers yet.
        let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
        serial.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: nil, fileHandleForWriting: FileHandle(forWritingAtPath: "/dev/null"))
        c.serialPorts = [serial]
        if extras.sound == true {
            // Only what the VM plays; the microphone of this Mac stays its own.
            let sound = VZVirtioSoundDeviceConfiguration(), out = VZVirtioSoundDeviceOutputStreamConfiguration()
            out.sink = VZHostAudioOutputStreamSink(); sound.streams = [out]; c.audioDevices = [sound]
        }
        let kept = extras.shares ?? [], shares = kept + forRun
        if !shares.isEmpty {
            let home = Home.current()
            try home.checkAllowed(self)
            try home.check(shares: kept, of: name)
            try home.check(forRun: forRun, besides: kept)
            let device = VZVirtioFileSystemDeviceConfiguration(tag: VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag)
            device.share = VZMultipleDirectoryShare(directories: Dictionary(shares.map { ($0.name, VZSharedDirectory(url: URL(filePath: $0.path), readOnly: !$0.writable)) }) { a, _ in a })
            c.directorySharingDevices = [device]
        }
        c.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        do { try c.validate() } catch { throw bad(error.localizedDescription) }
        return c
    }
}
