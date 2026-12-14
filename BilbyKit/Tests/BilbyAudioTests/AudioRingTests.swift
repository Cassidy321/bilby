import BilbyCore
import BilbyRing
import CoreAudio
import Foundation
import Testing

@testable import BilbyAudio

@Suite(.serialized)
struct AudioRingTests {
    @Test func theTapsInterleavedStereoComesOutAsItWent() throws {
        let ring = try AudioRing(sampleCapacity: 1_024, packetCapacity: 8)
        TestInput(interleaved: [0.1, -0.1, 0.2, -0.2, 0.3, -0.3], channels: 2).deliver(to: ring, hostTime: 7)

        let packets = ring.received()

        #expect(packets.map(\.hostTime) == [7])
        #expect(packets.first?.channels == 2)
        #expect(packets.first?.samples == [0.1, -0.1, 0.2, -0.2, 0.3, -0.3])
    }

    @Test func planarChannelsAreInterleaved() throws {
        let ring = try AudioRing(sampleCapacity: 1_024, packetCapacity: 8)
        TestInput(planar: [[1, 2, 3], [-1, -2, -3]]).deliver(to: ring, hostTime: 9)

        #expect(ring.received().first?.samples == [1, -1, 2, -2, 3, -3])
    }

    @Test func theBuffersBeforeTheFirstOneAreLeftOut() throws {
        let ring = try AudioRing(sampleCapacity: 1_024, packetCapacity: 8, firstBuffer: 1)
        TestInput(planar: [[9, 9], [1, 2], [-1, -2]]).deliver(to: ring, hostTime: 3)
        TestInput(planar: [[9, 9]]).deliver(to: ring, hostTime: 4)

        #expect(ring.received().map(\.samples) == [[1, -1, 2, -2]])
        #expect(ring.droppedFrames == 0)
    }

    @Test func monoStaysMono() throws {
        let ring = try AudioRing(sampleCapacity: 1_024, packetCapacity: 8)
        TestInput(planar: [[0.5, 0.25]]).deliver(to: ring, hostTime: 1)

        let packet = try #require(ring.received().first)
        #expect(packet.channels == 1)
        #expect(packet.samples == [0.5, 0.25])
    }

    @Test func eachPacketKeepsTheHostTimeOfItsFirstFrame() throws {
        let ring = try AudioRing(sampleCapacity: 1_024, packetCapacity: 8)
        TestInput(planar: [[0.5]]).deliver(to: ring, hostTime: 1_000, now: 1_200)
        TestInput(planar: [[0.5]]).deliver(to: ring, hostTime: 2_000, hostTimeValid: false, now: 2_300)

        #expect(ring.received().map(\.hostTime) == [1_000, 2_300])
    }

    @Test func eachPacketKeepsTheMachClocksReadWhenItArrived() throws {
        let ring = try AudioRing(sampleCapacity: 1_024, packetCapacity: 8)
        let before = HostTimeReading.now()
        TestInput(planar: [[0.5]]).deliver(to: ring, hostTime: 1)
        let after = HostTimeReading.now()

        var readings: [HostTimeReading] = []
        ring.drain { readings.append($0.capturedAt) }

        let reading = try #require(readings.first)
        #expect((before.absolute...after.absolute).contains(reading.absolute))
        #expect((before.continuous...after.continuous).contains(reading.continuous))
    }

    @Test func aPacketIsPlacedOnTheRecordingClock() throws {
        let ring = try AudioRing(sampleCapacity: 1_024, packetCapacity: 8)
        let clock = RecordingClock(clickedAt: Date(timeIntervalSince1970: 1_797_244_927), reading: .now())
        TestInput(planar: [[0.5]]).deliver(to: ring, hostTime: HostTimeReading.now().absolute)

        var seconds: [TimeInterval] = []
        ring.drain { seconds.append(clock.seconds(of: $0)) }

        #expect(seconds.count == 1)
        #expect(seconds.allSatisfy { (-0.001..<0.5).contains($0) })
    }

    @Test func aPacketThatWouldRunPastTheEndStartsAgainAtTheBeginning() throws {
        let ring = try AudioRing(sampleCapacity: 10, packetCapacity: 8)
        TestInput(planar: [[1, 2, 3, 4, 5, 6]]).deliver(to: ring, hostTime: 1)
        _ = ring.received()

        TestInput(planar: [[7, 8, 9, 10, 11, 12]]).deliver(to: ring, hostTime: 2)

        #expect(ring.received().first?.samples == [7, 8, 9, 10, 11, 12])
        #expect(ring.droppedFrames == 0)
    }

    @Test func aFullRingDropsAndCountsTheFramesThenRecovers() throws {
        let ring = try AudioRing(sampleCapacity: 8, packetCapacity: 8)
        TestInput(planar: [[1, 2, 3, 4], [1, 2, 3, 4]]).deliver(to: ring, hostTime: 1)
        TestInput(planar: [[5, 6], [5, 6]]).deliver(to: ring, hostTime: 2)

        #expect(ring.droppedFrames == 2)
        #expect(ring.received().map(\.hostTime) == [1])

        TestInput(planar: [[7, 8], [7, 8]]).deliver(to: ring, hostTime: 3)
        #expect(ring.received().map(\.samples) == [[7, 7, 8, 8]])
    }

    @Test func runningOutOfPacketSlotsDropsToo() throws {
        let ring = try AudioRing(sampleCapacity: 1_024, packetCapacity: 2)
        for hostTime: UInt64 in 1...3 {
            TestInput(planar: [[0.5]]).deliver(to: ring, hostTime: hostTime)
        }

        #expect(ring.received().map(\.hostTime) == [1, 2])
        #expect(ring.droppedFrames == 1)
    }

    @Test func aPacketBiggerThanTheRingIsDroppedWithoutHarm() throws {
        let ring = try AudioRing(sampleCapacity: 4, packetCapacity: 8)
        TestInput(planar: [[1, 2, 3, 4, 5]]).deliver(to: ring, hostTime: 1)
        TestInput(planar: [[1, 2, 3, 4]]).deliver(to: ring, hostTime: 2)

        #expect(ring.received().map(\.hostTime) == [2])
        #expect(ring.droppedFrames == 5)
    }

    @Test func emptyOrBrokenBuffersAreIgnored() throws {
        let ring = try AudioRing(sampleCapacity: 64, packetCapacity: 8)
        TestInput(planar: []).deliver(to: ring, hostTime: 1)
        TestInput(planar: [[]]).deliver(to: ring, hostTime: 2)
        let missing = TestInput(planar: [[1, 2]])
        missing.list[0].mData = nil
        missing.deliver(to: ring, hostTime: 3)
        let noChannel = TestInput(planar: [[1, 2]])
        noChannel.list[0].mNumberChannels = 0
        noChannel.deliver(to: ring, hostTime: 4)

        #expect(ring.received().isEmpty)
        #expect(ring.droppedFrames == 0)
    }

    @Test func aPacketStaysInTheRingWhenItCouldNotBeHandled() throws {
        let ring = try AudioRing(sampleCapacity: 64, packetCapacity: 8)
        TestInput(planar: [[0.5]]).deliver(to: ring, hostTime: 1)

        #expect(throws: CocoaError.self) { try ring.drain { _ in throw CocoaError(.fileWriteOutOfSpace) } }

        #expect(ring.received().map(\.hostTime) == [1])
    }

    @Test func refusesAnEmptyRing() {
        #expect(throws: AudioRingError.invalidCapacity) { try AudioRing(sampleCapacity: 0, packetCapacity: 8) }
        #expect(throws: AudioRingError.invalidCapacity) { try AudioRing(seconds: 0, sampleRate: 48_000, channels: 2) }
        #expect(throws: AudioRingError.invalidCapacity) {
            try AudioRing(seconds: .infinity, sampleRate: 48_000, channels: 2)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func underLoadEveryPacketArrivesOnceInOrderAndIntact() throws {
        let ring = try AudioRing(sampleCapacity: 8_192, packetCapacity: 64)
        let load = try Load.run(on: ring, packets: 10_000, retryWhenFull: true) { _ in }

        #expect(load.received == Array(0..<10_000))
        #expect(load.corrupted == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowReaderLosesWholePacketsAndCountsThem() throws {
        let ring = try AudioRing(sampleCapacity: 8_192, packetCapacity: 64)
        let load = try Load.run(on: ring, packets: 10_000, retryWhenFull: false) { index in
            if index.isMultiple(of: 1_000) { usleep(10_000) }
        }

        let dropped = Set(0..<10_000).subtracting(load.received)
        #expect(load.received == load.accepted)
        #expect(load.corrupted == 0)
        #expect(!dropped.isEmpty)
        #expect(load.droppedFrames == UInt64(dropped.map(Load.frames).reduce(0, +)))
    }
}

private struct Load {
    static let sentinel = UInt64.max
    static let maximumFrames = 512

    var received: [Int] = []
    var accepted: [Int] = []
    var corrupted = 0
    var droppedFrames: UInt64 = 0

    static func frames(_ packet: Int) -> Int {
        (packet &* 37) % maximumFrames + 1
    }

    static func sample(_ packet: Int, _ frame: Int, _ channel: Int) -> Float {
        Float((packet &* 131 &+ frame &* 7 &+ channel) % 65_536)
    }

    private struct Producer {
        let ring: UnsafeMutableRawPointer
        let packets: Int
        let retryWhenFull: Bool
        let accepted: UnsafeMutablePointer<Bool>
        let droppedFrames: UnsafeMutablePointer<UInt64>
    }

    static func run(
        on ring: AudioRing, packets: Int, retryWhenFull: Bool, pause: (Int) -> Void
    ) throws -> Load {
        let accepted = UnsafeMutablePointer<Bool>.allocate(capacity: packets)
        accepted.initialize(repeating: false, count: packets)
        let droppedFrames = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
        droppedFrames.initialize(to: 0)
        let producer = UnsafeMutablePointer<Producer>.allocate(capacity: 1)
        producer.initialize(
            to: Producer(
                ring: ring.context, packets: packets, retryWhenFull: retryWhenFull, accepted: accepted,
                droppedFrames: droppedFrames))
        defer {
            accepted.deallocate()
            droppedFrames.deallocate()
            producer.deallocate()
        }

        var thread: pthread_t?
        guard pthread_create(&thread, nil, { Load.produce($0) }, producer) == 0, let thread else {
            throw POSIXError(.EAGAIN)
        }
        var load = Load()
        var finished = false
        while !finished {
            var drained = false
            ring.drain { packet in
                drained = true
                guard packet.hostTime != sentinel else {
                    finished = true
                    return
                }
                let index = Int(packet.hostTime)
                load.received.append(index)
                if !intact(packet, index) { load.corrupted += 1 }
                pause(load.received.count)
            }
            if !drained { sched_yield() }
        }
        pthread_join(thread, nil)
        load.accepted = (0..<packets).filter { accepted[$0] }
        load.droppedFrames = droppedFrames.pointee
        return load
    }

    private static func intact(_ packet: AudioPacket, _ index: Int) -> Bool {
        guard packet.channels == 2, packet.frames == frames(index) else { return false }
        for frame in 0..<packet.frames {
            for channel in 0..<2 where packet.samples[frame * 2 + channel] != sample(index, frame, channel) {
                return false
            }
        }
        return true
    }

    private static func produce(_ context: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
        let producer = context.assumingMemoryBound(to: Producer.self).pointee
        let ring = OpaquePointer(producer.ring)
        let left = UnsafeMutablePointer<Float>.allocate(capacity: maximumFrames)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: maximumFrames)
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer {
            left.deallocate()
            right.deallocate()
            free(list.unsafeMutablePointer)
        }
        for packet in 0..<producer.packets {
            let count = frames(packet)
            for frame in 0..<count {
                left[frame] = sample(packet, frame, 0)
                right[frame] = sample(packet, frame, 1)
            }
            let size = UInt32(count * MemoryLayout<Float>.size)
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: size, mData: left)
            list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: size, mData: right)
            var written = bilby_ring_write(ring, UInt64(packet), list.unsafePointer)
            while !written && producer.retryWhenFull {
                sched_yield()
                written = bilby_ring_write(ring, UInt64(packet), list.unsafePointer)
            }
            producer.accepted[packet] = written
        }
        producer.droppedFrames.pointee = bilby_ring_dropped_frames(ring)
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: left)
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: right)
        while !bilby_ring_write(ring, sentinel, list.unsafePointer) { sched_yield() }
        return nil
    }
}
