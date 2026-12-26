import AVFoundation

enum TestMovie {
    static func write(to url: URL, seconds: Int, fps: Int32, width: Int = 320, height: Int = 180, sound: Double = 0) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        if sound > 0 { writer.add(audio) }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        // Звук сразу целиком: иначе запись картинки ждёт его и не идёт дальше.
        if sound > 0 {
            while !audio.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            audio.append(try silence(samples: Int(sound * 48000)))
            audio.markAsFinished()
        }
        for i in 0..<(seconds * Int(fps)) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            memset(CVPixelBufferGetBaseAddress(buffer!), Int32(i * 2 % 255), CVPixelBufferGetDataSize(buffer!))
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: Int64(i), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    private static func silence(samples: Int) throws -> CMSampleBuffer {
        let format = try CMAudioFormatDescription(audioStreamBasicDescription: AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0))
        let block = try CMBlockBuffer(length: samples * 2, flags: .assureMemoryNow)
        try block.fillDataBytes(with: 0)
        return try CMSampleBuffer(dataBuffer: block, formatDescription: format, numSamples: samples,
                                  sampleTimings: [CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)],
                                  sampleSizes: [2])
    }
}
