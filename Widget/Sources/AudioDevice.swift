import CoreAudio
import Foundation

/// The microphone she listens through and the speaker she talks out of, named
/// explicitly instead of following whatever the system default happens to be.
///
/// macOS has no Swift API for this — AVAudioSession is iOS only — so it is
/// CoreAudio's device list, which is four property reads and no dependency.
enum AudioDevice {
    struct Entry {
        let id: AudioDeviceID
        let uid: String     // survives reboots and reconnects; the id does not
        let name: String
    }

    /// Every device that can actually carry audio in the given direction.
    static func list(input: Bool) -> [Entry] {
        var addr = address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0
        else { return [] }
        var ids = [AudioDeviceID](repeating: 0,
                                  count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr
        else { return [] }

        return ids.compactMap { id -> Entry? in
            guard channels(id, input: input) > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName)
            else { return nil }
            return Entry(id: id, uid: uid, name: name)
        }.sorted { $0.name < $1.name }
    }

    /// nil when the chosen device is unplugged — callers fall back to the default.
    static func id(uid: String, input: Bool) -> AudioDeviceID? {
        list(input: input).first { $0.uid == uid }?.id
    }

    // MARK: - CoreAudio plumbing

    private static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ id: AudioDeviceID,
                               _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        // CoreAudio hands back a +1 string; Unmanaged is how that gets released.
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0)
        }
        guard status == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    /// A device is an input or an output depending on which scope has channels;
    /// most have one direction, some (headsets) have both.
    private static func channels(_ id: AudioDeviceID, input: Bool) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration,
                           input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0
        else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(
            raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
