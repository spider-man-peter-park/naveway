import CoreAudio
import Foundation

/// Read only the identifiers of active input devices. No audio data, process
/// names or bundle identifiers are needed to supplement AVFoundation.
enum ActiveMicrophoneInputs {
    typealias Words = (AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope) -> [UInt32]?

    static func current() -> Set<String> {
        guard #available(macOS 14.2, *) else { return [] }
        return collect(excluding: getpid(), read: words, uid: deviceUID)
    }

    @available(macOS 14.2, *)
    static func collect(excluding ownPID: pid_t, read: Words, uid: (AudioDeviceID) -> String?) -> Set<String> {
        let global = kAudioObjectPropertyScopeGlobal
        guard let processes = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, global)
        else { return [] }
        var active = Set<AudioDeviceID>()
        for process in processes where process != kAudioObjectUnknown {
            guard read(process, kAudioProcessPropertyIsRunningInput, global) == [1],
                  let pid = read(process, kAudioProcessPropertyPID, global)?.first,
                  let other = pid_t(exactly: pid), other > 0, other != ownPID,
                  let devices = read(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput)
            else { continue }
            active.formUnion(devices)
        }
        active.remove(kAudioObjectUnknown)
        return Set(active.compactMap(uid).filter { !$0.isEmpty })
    }

    private static func words(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                              _ scope: AudioObjectPropertyScope) -> [UInt32]? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        let stride = UInt32(MemoryLayout<UInt32>.stride)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr,
              size <= 1_048_576, size.isMultiple(of: stride) else { return nil }
        if size == 0 { return [] }
        var values = [UInt32](repeating: 0, count: Int(size / stride))
        // Processes or devices may disappear between the size and data queries.
        let status = values.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr, size.isMultiple(of: stride), Int(size / stride) <= values.count else { return nil }
        return Array(values.prefix(Int(size / stride)))
    }

    private static func deviceUID(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
