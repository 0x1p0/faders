import CoreAudio
import XCTest
@testable import Faders

/// Builds an AudioBufferList whose buffers are backed by Swift arrays.
private final class BufferList {
    let pointer: UnsafeMutableAudioBufferListPointer
    private var storage: [UnsafeMutablePointer<Float>] = []

    /// `layout` is the channel count of each buffer; every buffer holds `frames` interleaved frames.
    init(layout: [Int], frames: Int, fill: (_ buffer: Int, _ frame: Int, _ channel: Int) -> Float = { _, _, _ in 0 }) {
        pointer = AudioBufferList.allocate(maximumBuffers: layout.count)
        for (index, channels) in layout.enumerated() {
            let data = UnsafeMutablePointer<Float>.allocate(capacity: frames * channels)
            for f in 0..<frames { for c in 0..<channels { data[f * channels + c] = fill(index, f, c) } }
            storage.append(data)
            pointer[index] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4), mData: data)
        }
    }

    func sample(buffer: Int, frame: Int, channel: Int) -> Float {
        let channels = Int(pointer[buffer].mNumberChannels)
        return storage[buffer][frame * channels + channel]
    }

    deinit {
        storage.forEach { $0.deallocate() }
        free(pointer.unsafeMutablePointer)
    }
}

final class TapRendererTests: XCTestCase {
    private let frames = 64

    private func render(_ renderer: TapRenderer, _ input: BufferList, _ output: BufferList) {
        renderer.render(input: UnsafePointer(input.pointer.unsafeMutablePointer), output: output.pointer.unsafeMutablePointer)
    }

    func testUnityGainCopiesStereoTap() {
        let renderer = TapRenderer(gain: 1)
        let input = BufferList(layout: [2], frames: frames) { _, f, c in c == 0 ? 0.25 : -0.5 + Float(f) * 0.001 }
        let output = BufferList(layout: [2], frames: frames) { _, _, _ in 9 } // garbage must be cleared
        render(renderer, input, output)
        for f in 0..<frames {
            XCTAssertEqual(output.sample(buffer: 0, frame: f, channel: 0), 0.25, accuracy: 1e-6)
            XCTAssertEqual(output.sample(buffer: 0, frame: f, channel: 1), -0.5 + Float(f) * 0.001, accuracy: 1e-6)
        }
    }

    func testSkipsPhysicalInputStreamsBeforeTap() {
        let renderer = TapRenderer(gain: 1)
        renderer.inputStreamOffset = 1
        // Stream 0 is a headset mic (mono, loud); stream 1 is the tap.
        let input = BufferList(layout: [1, 2], frames: frames) { b, _, c in b == 0 ? 0.9 : (c == 0 ? 0.1 : 0.2) }
        let output = BufferList(layout: [2], frames: frames)
        render(renderer, input, output)
        XCTAssertEqual(output.sample(buffer: 0, frame: 10, channel: 0), 0.1, accuracy: 1e-6)
        XCTAssertEqual(output.sample(buffer: 0, frame: 10, channel: 1), 0.2, accuracy: 1e-6)
    }

    func testMonoOutputDownmixes() {
        let renderer = TapRenderer(gain: 1)
        let input = BufferList(layout: [2], frames: frames) { _, _, c in c == 0 ? 0.2 : 0.4 }
        let output = BufferList(layout: [1], frames: frames)
        render(renderer, input, output)
        XCTAssertEqual(output.sample(buffer: 0, frame: 5, channel: 0), 0.3, accuracy: 1e-6)
    }

    func testMultichannelDeviceGetsFrontPairOnly() {
        let renderer = TapRenderer(gain: 1)
        let input = BufferList(layout: [2], frames: frames) { _, _, c in c == 0 ? 0.2 : 0.4 }
        let output = BufferList(layout: [6], frames: frames) { _, _, _ in 1 }
        render(renderer, input, output)
        XCTAssertEqual(output.sample(buffer: 0, frame: 3, channel: 0), 0.2, accuracy: 1e-6)
        XCTAssertEqual(output.sample(buffer: 0, frame: 3, channel: 1), 0.4, accuracy: 1e-6)
        for c in 2..<6 { XCTAssertEqual(output.sample(buffer: 0, frame: 3, channel: c), 0) }
    }

    func testNonInterleavedBuffers() {
        let renderer = TapRenderer(gain: 0.5)
        let input = BufferList(layout: [1, 1], frames: frames) { b, _, _ in b == 0 ? 0.4 : 0.8 }
        let output = BufferList(layout: [1, 1], frames: frames)
        render(renderer, input, output)
        XCTAssertEqual(output.sample(buffer: 0, frame: 0, channel: 0), 0.2, accuracy: 1e-6)
        XCTAssertEqual(output.sample(buffer: 1, frame: 0, channel: 0), 0.4, accuracy: 1e-6)
    }

    func testGainChangeRampsWithoutJumping() {
        let renderer = TapRenderer(gain: 1)
        renderer.gain = 0
        let input = BufferList(layout: [2], frames: frames) { _, _, _ in 1 }
        let output = BufferList(layout: [2], frames: frames)
        render(renderer, input, output)
        var previous: Float = 1
        for f in 0..<frames {
            let value = output.sample(buffer: 0, frame: f, channel: 0)
            XCTAssertLessThanOrEqual(value, previous + 1e-6)
            XCTAssertLessThan(previous - value, 0.05, "step too large at frame \(f)")
            previous = value
        }
        XCTAssertEqual(previous, 0, accuracy: 1e-5)

        // Next buffer is fully silent.
        render(renderer, input, output)
        XCTAssertEqual(output.sample(buffer: 0, frame: frames / 2, channel: 1), 0, accuracy: 1e-6)
    }

    func testBoostIsSoftLimited() {
        let renderer = TapRenderer(gain: 1.5)
        let input = BufferList(layout: [2], frames: frames) { _, f, _ in f.isMultiple(of: 2) ? 0.95 : -0.95 }
        let output = BufferList(layout: [2], frames: frames)
        render(renderer, input, output)
        for f in 0..<frames {
            let value = output.sample(buffer: 0, frame: f, channel: 0)
            XCTAssertLessThanOrEqual(abs(value), 1.0)
            XCTAssertGreaterThan(abs(value), 0.95, "boost should still be louder than the source")
        }
    }

    func testQuietSignalIsUntouchedByLimiter() {
        let renderer = TapRenderer(gain: 1.4)
        let input = BufferList(layout: [2], frames: frames) { _, _, _ in 0.1 }
        let output = BufferList(layout: [2], frames: frames)
        render(renderer, input, output)
        XCTAssertEqual(output.sample(buffer: 0, frame: 7, channel: 0), 0.14, accuracy: 1e-6)
    }

    func testPeakIsPreFaderAndResets() {
        let renderer = TapRenderer(gain: 0)
        let input = BufferList(layout: [2], frames: frames) { _, f, c in f == 20 && c == 1 ? -0.7 : 0.1 }
        let output = BufferList(layout: [2], frames: frames)
        render(renderer, input, output)
        XCTAssertEqual(renderer.takePeak(), 0.7, accuracy: 1e-6)
        XCTAssertEqual(renderer.takePeak(), 0)
    }

    func testDuckFadesGraduallyAndRecovers() {
        let renderer = TapRenderer(gain: 1)
        renderer.duck = 0.3
        let input = BufferList(layout: [2], frames: 512) { _, _, _ in 1 }
        let output = BufferList(layout: [2], frames: 512)
        render(renderer, input, output)
        let afterOneBuffer = output.sample(buffer: 0, frame: 511, channel: 0)
        XCTAssertLessThan(afterOneBuffer, 1)
        XCTAssertGreaterThan(afterOneBuffer, 0.9, "duck should fade, not jump")

        for _ in 0..<40 { render(renderer, input, output) }
        XCTAssertEqual(output.sample(buffer: 0, frame: 511, channel: 0), 0.3, accuracy: 1e-4)

        renderer.duck = 1
        for _ in 0..<40 { render(renderer, input, output) }
        XCTAssertEqual(output.sample(buffer: 0, frame: 511, channel: 0), 1, accuracy: 1e-4)
    }

    func testMissingTapDataProducesSilence() {
        let renderer = TapRenderer(gain: 1)
        renderer.inputStreamOffset = 1 // only the physical stream is present
        let input = BufferList(layout: [2], frames: frames) { _, _, _ in 0.5 }
        let output = BufferList(layout: [2], frames: frames) { _, _, _ in 0.3 }
        render(renderer, input, output)
        XCTAssertEqual(output.sample(buffer: 0, frame: 0, channel: 0), 0)
    }
}

final class SettingsTests: XCTestCase {
    func testDefaultSettingsAreNotPersisted() {
        XCTAssertTrue(ChannelSettings().isDefault)
        XCTAssertFalse(ChannelSettings(volume: 0.5).isDefault)
        XCTAssertFalse(ChannelSettings(isMuted: true).isDefault)
        XCTAssertFalse(ChannelSettings(deviceUID: "x").isDefault)
    }
}
