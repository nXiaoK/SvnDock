@testable import SvnKit
import Testing
import TestSupport

struct WorkingCopyLaneTests {
    @Test(arguments: [[1, 1, 1, 1], [3, 1]])
    func admitsFourReadPermitsAndKeepsTheWriterExclusive(_ permits: [Int]) async throws {
        let (enqueues, enqueue) = AsyncStream<Void>.makeStream()
        let lane = WorkingCopyLane { enqueue.yield(()) }
        let (started, announce) = AsyncStream<Int>.makeStream()
        let readGates = permits.indices.map { _ in AsyncStream<Void>.makeStream() }
        let (writerStarted, announceWriter) = AsyncStream<Void>.makeStream()
        let (releaseWriter, releaseWrite) = AsyncStream<Void>.makeStream()
        defer {
            for gate in readGates { gate.continuation.finish() }
            releaseWrite.finish()
        }
        let state = LeaseObservation()

        let reads = permits.enumerated().map { number, width in
            Task {
                try await lane.withRead(permits: width) {
                    await state.startRead(permits: width)
                    announce.yield(number)
                    var iterator = readGates[number].stream.makeAsyncIterator()
                    _ = await iterator.next()
                    await state.endRead(permits: width)
                }
            }
        }
        var numbers: Set<Int> = []
        for _ in permits {
            numbers.insert(try await firstEvent(in: started))
            _ = try await firstEvent(in: enqueues)
        }
        #expect(numbers == Set(permits.indices))

        let writer = Task {
            try await lane.withWrite {
                await state.startWrite()
                announceWriter.yield(())
                var iterator = releaseWriter.makeAsyncIterator()
                _ = await iterator.next()
                await state.endWrite()
            }
        }
        _ = try await firstEvent(in: enqueues)
        let subsequentRead = Task {
            try await lane.withRead {
                await state.startRead()
                #expect(await state.writerHasFinished)
                await state.endRead()
            }
        }
        _ = try await firstEvent(in: enqueues)
        for gate in readGates { gate.continuation.yield(()) }
        _ = try await firstEvent(in: writerStarted)
        releaseWrite.yield(())
        for read in reads { try await read.value }
        try await writer.value
        try await subsequentRead.value
        #expect(await state.maximumReaders == 4)
        #expect(await state.overlaps == 0)
    }

    @Test func cancelledQueuedReadCompletesWhileWriterStillHoldsTheLane() async throws {
        let (enqueues, enqueue) = AsyncStream<Void>.makeStream()
        let lane = WorkingCopyLane { enqueue.yield(()) }
        let (writerStarted, announce) = AsyncStream<Void>.makeStream()
        let (releaseWriter, release) = AsyncStream<Void>.makeStream()
        let (completion, complete) = AsyncStream<Bool>.makeStream()
        defer { release.finish() }
        let writer = Task {
            try await lane.withWrite {
                announce.yield(())
                var iterator = releaseWriter.makeAsyncIterator()
                _ = await iterator.next()
            }
        }
        _ = try await firstEvent(in: writerStarted)
        _ = try await firstEvent(in: enqueues)
        let reader = Task {
            do {
                try await lane.withRead {}
                complete.yield(false)
            } catch {
                complete.yield(error is CancellationError)
            }
        }
        _ = try await firstEvent(in: enqueues)
        reader.cancel()
        #expect(try await firstEvent(in: completion))
        release.yield(())
        try await writer.value
        await reader.value
        try await lane.withRead {}
    }
}

private actor LeaseObservation {
    private var readers = 0
    private var writing = false
    private(set) var maximumReaders = 0
    private(set) var overlaps = 0
    private(set) var writerHasFinished = false

    func startRead(permits: Int = 1) {
        if writing { overlaps += 1 }
        readers += permits
        maximumReaders = max(maximumReaders, readers)
    }

    func endRead(permits: Int = 1) { readers -= permits }

    func startWrite() {
        if readers > 0 || writing { overlaps += 1 }
        writing = true
    }

    func endWrite() {
        writing = false
        writerHasFinished = true
    }
}
