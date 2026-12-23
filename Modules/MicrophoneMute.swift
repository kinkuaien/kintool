import CoreAudio

struct MicrophoneControl {
    private let device: AudioDeviceID
    private let selector: AudioObjectPropertySelector

    static func current() -> Self? {
        var scope = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                               mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &scope, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }

        for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar] {
            let control = Self(device: device, selector: selector)
            var address = control.address
            var writable = DarwinBoolean(false)
            if AudioObjectIsPropertySettable(device, &address, &writable) == noErr,
               writable.boolValue, control.value() != nil { return control }
        }
        return nil
    }

    private var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    var isMuteProperty: Bool { selector == kAudioDevicePropertyMute }
    var mutedValue: UInt32 { isMuteProperty ? 1 : Float32(0).bitPattern }

    func value() -> UInt32? {
        var address = address
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    func set(_ value: UInt32) -> Bool {
        var address = address
        var value = value
        return AudioObjectSetPropertyData(device, &address, 0, nil,
                                          UInt32(MemoryLayout.size(ofValue: value)), &value) == noErr
    }
}
