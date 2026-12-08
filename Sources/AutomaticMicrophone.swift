import Foundation

/// One audio input as the microphone choice sees it. Plain values, so the
/// choice is tested without hardware (`AudioDevice.resolvedCaptureDevice`
/// builds these from the live devices).
struct MicrophoneCandidate: Equatable, Sendable {
    enum Transport: Equatable, Sendable {
        case builtIn, bluetooth, bluetoothLE, usb, other

        /// From CoreAudio's `kAudioDeviceTransportType...` four-character codes.
        init(coreAudioTransportType code: UInt32) {
            switch code {
            case 0x626C_746E: self = .builtIn      // 'bltn'
            case 0x626C_7565: self = .bluetooth    // 'blue'
            case 0x626C_6561: self = .bluetoothLE  // 'blea'
            case 0x7573_6220: self = .usb          // 'usb '
            default: self = .other
            }
        }

        var isBluetooth: Bool { self == .bluetooth || self == .bluetoothLE }
    }

    let uid: String
    let name: String
    let transport: Transport
    let hasInput: Bool
}

/// The one place that decides which microphone a recording, the level meter
/// and the "Automatic (name)" label use.
///
/// A Bluetooth headset as the system input starts every recording with about
/// 0.6 s of silence while it switches into its phone-quality microphone mode,
/// so Automatic skips it when the Mac has a built-in microphone. A headset
/// chosen by name is always used.
enum AutomaticMicrophone {
    /// The stored setting's value for Automatic.
    static let automaticID = "default"

    static func isAutomatic(_ selectedUID: String?) -> Bool {
        guard let selectedUID else { return true }
        return selectedUID.isEmpty || selectedUID == automaticID
    }

    /// The device to use for the stored selection: the chosen device when it
    /// is connected, otherwise the automatic choice.
    static func resolve(
        selectedUID: String?,
        systemDefaultUID: String?,
        devices: [MicrophoneCandidate]
    ) -> MicrophoneCandidate? {
        let inputs = devices.filter(\.hasInput)
        if !isAutomatic(selectedUID), let chosen = inputs.first(where: { $0.uid == selectedUID }) {
            return chosen
        }
        return choose(systemDefaultUID: systemDefaultUID, devices: inputs)
    }

    /// Automatic: the system default input, unless it is Bluetooth and a
    /// built-in microphone exists. With no usable default, the built-in
    /// microphone, else the first input.
    static func choose(systemDefaultUID: String?, devices: [MicrophoneCandidate]) -> MicrophoneCandidate? {
        let inputs = devices.filter(\.hasInput)
        let builtIn = inputs.first { $0.transport == .builtIn }
        guard let systemDefault = inputs.first(where: { $0.uid == systemDefaultUID }) else {
            return builtIn ?? inputs.first
        }
        if systemDefault.transport.isBluetooth, let builtIn {
            return builtIn
        }
        return systemDefault
    }
}
