import Foundation

enum AutomaticMicrophoneTests {
    static func run() {
        transportCodes()
        bluetoothDefaultWithBuiltIn()
        bluetoothLEDefaultWithBuiltIn()
        bluetoothDefaultWithoutBuiltIn()
        wiredAndUSBDefaults()
        builtInDefault()
        noDevices()
        missingDefault()
        explicitSelectionUntouched()
    }

    private static let builtIn = MicrophoneCandidate(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", transport: .builtIn, hasInput: true)
    private static let headset = MicrophoneCandidate(uid: "AA-BB-CC:input", name: "Test Headset", transport: .bluetooth, hasInput: true)
    private static let leHeadset = MicrophoneCandidate(uid: "LE-1:input", name: "LE Buds", transport: .bluetoothLE, hasInput: true)
    private static let usb = MicrophoneCandidate(uid: "usb-1", name: "USB Mic", transport: .usb, hasInput: true)
    private static let wired = MicrophoneCandidate(uid: "interface-1", name: "Audio Interface", transport: .other, hasInput: true)
    private static let speakers = MicrophoneCandidate(uid: "speakers", name: "Speakers", transport: .builtIn, hasInput: false)

    private static func transportCodes() {
        TestSupport.expectEqual(MicrophoneCandidate.Transport(coreAudioTransportType: 0x626C_746E), .builtIn)
        TestSupport.expectEqual(MicrophoneCandidate.Transport(coreAudioTransportType: 0x626C_7565), .bluetooth)
        TestSupport.expectEqual(MicrophoneCandidate.Transport(coreAudioTransportType: 0x626C_6561), .bluetoothLE)
        TestSupport.expectEqual(MicrophoneCandidate.Transport(coreAudioTransportType: 0x7573_6220), .usb)
        TestSupport.expectEqual(MicrophoneCandidate.Transport(coreAudioTransportType: 0), .other)
    }

    private static func bluetoothDefaultWithBuiltIn() {
        let chosen = AutomaticMicrophone.choose(systemDefaultUID: headset.uid, devices: [headset, builtIn])
        TestSupport.expectEqual(chosen, builtIn)
        TestSupport.expectEqual(
            AutomaticMicrophone.resolve(selectedUID: "default", systemDefaultUID: headset.uid, devices: [headset, builtIn]),
            builtIn
        )
    }

    private static func bluetoothLEDefaultWithBuiltIn() {
        TestSupport.expectEqual(
            AutomaticMicrophone.choose(systemDefaultUID: leHeadset.uid, devices: [leHeadset, usb, builtIn]),
            builtIn
        )
    }

    private static func bluetoothDefaultWithoutBuiltIn() {
        // Mac mini or a closed-lid desk: the headset is all there is (plus a
        // built-in output with no input, which does not count).
        TestSupport.expectEqual(
            AutomaticMicrophone.choose(systemDefaultUID: headset.uid, devices: [headset, speakers]),
            headset
        )
        TestSupport.expectEqual(
            AutomaticMicrophone.choose(systemDefaultUID: headset.uid, devices: [usb, headset]),
            headset
        )
    }

    private static func wiredAndUSBDefaults() {
        TestSupport.expectEqual(AutomaticMicrophone.choose(systemDefaultUID: usb.uid, devices: [builtIn, usb, headset]), usb)
        TestSupport.expectEqual(AutomaticMicrophone.choose(systemDefaultUID: wired.uid, devices: [builtIn, wired]), wired)
    }

    private static func builtInDefault() {
        TestSupport.expectEqual(AutomaticMicrophone.choose(systemDefaultUID: builtIn.uid, devices: [headset, builtIn]), builtIn)
        TestSupport.expectEqual(AutomaticMicrophone.resolve(selectedUID: "", systemDefaultUID: builtIn.uid, devices: [builtIn]), builtIn)
        TestSupport.expectEqual(AutomaticMicrophone.resolve(selectedUID: nil, systemDefaultUID: builtIn.uid, devices: [builtIn]), builtIn)
    }

    private static func noDevices() {
        TestSupport.expect(AutomaticMicrophone.choose(systemDefaultUID: nil, devices: []) == nil, "No devices: nothing")
        TestSupport.expect(AutomaticMicrophone.choose(systemDefaultUID: "gone", devices: []) == nil, "Stale default: nothing")
        TestSupport.expect(
            AutomaticMicrophone.resolve(selectedUID: headset.uid, systemDefaultUID: nil, devices: [speakers]) == nil,
            "Only an output: nothing"
        )
    }

    private static func missingDefault() {
        TestSupport.expectEqual(AutomaticMicrophone.choose(systemDefaultUID: nil, devices: [headset, builtIn]), builtIn)
        TestSupport.expectEqual(AutomaticMicrophone.choose(systemDefaultUID: "gone", devices: [usb, headset]), usb)
    }

    private static func explicitSelectionUntouched() {
        // A headset chosen by name is used even with a built-in microphone.
        TestSupport.expectEqual(
            AutomaticMicrophone.resolve(selectedUID: headset.uid, systemDefaultUID: builtIn.uid, devices: [builtIn, headset]),
            headset
        )
        TestSupport.expectEqual(
            AutomaticMicrophone.resolve(selectedUID: usb.uid, systemDefaultUID: headset.uid, devices: [builtIn, headset, usb]),
            usb
        )
        // A chosen device that is unplugged falls back to the automatic choice.
        TestSupport.expectEqual(
            AutomaticMicrophone.resolve(selectedUID: "unplugged", systemDefaultUID: headset.uid, devices: [builtIn, headset]),
            builtIn
        )
        TestSupport.expect(AutomaticMicrophone.isAutomatic("default"), "\"default\" is Automatic")
        TestSupport.expect(!AutomaticMicrophone.isAutomatic(headset.uid), "A uid is a choice")
    }
}
