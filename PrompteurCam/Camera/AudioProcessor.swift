import CoreAudio
import CoreMedia
import Foundation

/// Niveaux affichés par le crête-mètre, après le gain qui sera vraiment enregistré.
struct AudioLevels {
    var left: Float
    var right: Float
    var clipping: Bool
}

/// Applique le gain micro sur une copie des échantillons.
/// Le tampon de la caméra n’est jamais modifié : le pipeline système le réutilise.
enum AudioProcessor {

    /// Retourne le tampon à écrire et les niveaux 0...1. En cas de doute, le son original passe tel quel.
    static func process(_ sampleBuffer: CMSampleBuffer, gainDecibels: Float) -> (CMSampleBuffer, AudioLevels) {
        let gain = CameraMath.linearGain(fromDecibels: gainDecibels)
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mChannelsPerFrame >= 1,
              description.mChannelsPerFrame <= 8
        else {
            return (sampleBuffer, AudioLevels(left: 0, right: 0, clipping: false))
        }

        var list = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 0, mDataByteSize: 0, mData: nil)
        )
        var block: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &list,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &block
        )
        guard status == noErr,
              let source = list.mBuffers.mData,
              list.mBuffers.mDataByteSize > 0,
              list.mBuffers.mDataByteSize < 1_000_000
        else {
            return (sampleBuffer, AudioLevels(left: 0, right: 0, clipping: false))
        }

        let byteCount = Int(list.mBuffers.mDataByteSize)
        let copy = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
        copy.copyMemory(from: source, byteCount: byteCount)
        defer { copy.deallocate() }

        let isFloat = (description.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let channels = Int(description.mChannelsPerFrame)
        let levels: AudioLevels
        if isFloat && description.mBitsPerChannel == 32 {
            levels = amplifyFloat(copy, byteCount: byteCount, channels: channels, gain: gain)
        } else if !isFloat && description.mBitsPerChannel == 16 {
            levels = amplifyInt16(copy, byteCount: byteCount, channels: channels, gain: gain)
        } else {
            return (sampleBuffer, AudioLevels(left: 0, right: 0, clipping: false))
        }

        guard abs(gain - 1) > 0.01, let gained = makeSampleBuffer(
            data: copy,
            byteCount: byteCount,
            format: format,
            template: sampleBuffer
        ) else {
            return (sampleBuffer, levels)
        }
        return (gained, levels)
    }

    /// Multiplie des échantillons flottants et calcule le niveau gauche / droit.
    private static func amplifyFloat(
        _ data: UnsafeMutableRawPointer,
        byteCount: Int,
        channels: Int,
        gain: Float
    ) -> AudioLevels {
        let count = byteCount / MemoryLayout<Float>.size
        let samples = data.bindMemory(to: Float.self, capacity: count)
        var peaks = [Float](repeating: 0, count: max(channels, 1))
        var sums = [Float](repeating: 0, count: max(channels, 1))
        var clipping = false
        let frames = count / max(channels, 1)
        for index in 0..<count {
            var value = samples[index] * gain
            if value > 1 || value < -1 { clipping = true }
            value = CameraMath.clamp(value, min: -1, max: 1)
            samples[index] = value
            let channel = channels > 0 ? index % channels : 0
            peaks[channel] = max(peaks[channel], abs(value))
            sums[channel] += value * value
        }
        return levels(peaks: peaks, sums: sums, frames: frames, clipping: clipping)
    }

    /// Multiplie des échantillons 16 bits. Le dépassement devient un écrêtage, pas un dépassement mémoire.
    private static func amplifyInt16(
        _ data: UnsafeMutableRawPointer,
        byteCount: Int,
        channels: Int,
        gain: Float
    ) -> AudioLevels {
        let count = byteCount / MemoryLayout<Int16>.size
        let samples = data.bindMemory(to: Int16.self, capacity: count)
        var peaks = [Float](repeating: 0, count: max(channels, 1))
        var sums = [Float](repeating: 0, count: max(channels, 1))
        var clipping = false
        let frames = count / max(channels, 1)
        for index in 0..<count {
            let scaled = Float(samples[index]) * gain
            if scaled > 32_767 || scaled < -32_768 { clipping = true }
            let clamped = CameraMath.clamp(scaled, min: -32_768, max: 32_767)
            samples[index] = Int16(clamped)
            let unit = clamped / 32_768
            let channel = channels > 0 ? index % channels : 0
            peaks[channel] = max(peaks[channel], abs(unit))
            sums[channel] += unit * unit
        }
        return levels(peaks: peaks, sums: sums, frames: frames, clipping: clipping)
    }

    /// Transforme pics et moyennes en niveaux d’affichage. Un seul canal est copié des deux côtés.
    private static func levels(peaks: [Float], sums: [Float], frames: Int, clipping: Bool) -> AudioLevels {
        func rms(_ channel: Int) -> Float {
            guard frames > 0, channel < sums.count else { return 0 }
            return min(1, sqrt(sums[channel] / Float(frames)) * 2.2)
        }
        let left = rms(0)
        let right = peaks.count > 1 ? rms(1) : left
        let clipped = clipping || peaks.contains { $0 >= 0.99 }
        return AudioLevels(left: left, right: right, clipping: clipped)
    }

    /// Construit un nouveau tampon audio avec les mêmes temps que l’original.
    private static func makeSampleBuffer(
        data: UnsafeRawPointer,
        byteCount: Int,
        format: CMFormatDescription,
        template: CMSampleBuffer
    ) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &block
        ) == noErr, let block else { return nil }

        guard CMBlockBufferReplaceDataBytes(
            with: data,
            blockBuffer: block,
            offsetIntoDestination: 0,
            dataLength: byteCount
        ) == noErr else { return nil }

        var timingCount: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(
            template,
            entryCount: 0,
            arrayToFill: nil,
            entriesNeededOut: &timingCount
        )
        guard timingCount > 0, timingCount < 256 else { return nil }
        var timings = Array(
            repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid),
            count: timingCount
        )
        let timingStatus = timings.withUnsafeMutableBufferPointer { pointer in
            CMSampleBufferGetSampleTimingInfoArray(
                template,
                entryCount: timingCount,
                arrayToFill: pointer.baseAddress,
                entriesNeededOut: &timingCount
            )
        }
        guard timingStatus == noErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        let created = timings.withUnsafeBufferPointer { pointer in
            CMSampleBufferCreate(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                dataReady: true,
                makeDataReadyCallback: nil,
                refcon: nil,
                formatDescription: format,
                sampleCount: CMSampleBufferGetNumSamples(template),
                sampleTimingEntryCount: timings.count,
                sampleTimingArray: pointer.baseAddress,
                sampleSizeEntryCount: 0,
                sampleSizeArray: nil,
                sampleBufferOut: &sampleBuffer
            )
        }
        guard created == noErr else { return nil }
        return sampleBuffer
    }
}
