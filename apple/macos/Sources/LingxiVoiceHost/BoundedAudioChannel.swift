import Foundation

public struct AudioBackpressure: Error, Equatable, Sendable {
    public init() {}
}

public final class BoundedAudioChannel: @unchecked Sendable {
    public let capacity: Int

    private var values: [AudioSegment?]
    private var head = 0
    private var tail = 0
    private var storedCount = 0
    private var closed = false
    private let lock = NSLock()

    public init(capacity: Int = 4) {
        precondition(capacity > 0)
        self.capacity = capacity
        values = Array(repeating: nil, count: capacity)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedCount
    }

    public func enqueue(_ segment: AudioSegment) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { throw AudioBackpressure() }
        guard storedCount < capacity else { throw AudioBackpressure() }
        values[tail] = segment
        tail = (tail + 1) % capacity
        storedCount += 1
    }

    public func dequeue() -> AudioSegment? {
        lock.lock()
        defer { lock.unlock() }
        guard storedCount > 0 else { return nil }
        let value = values[head]
        values[head] = nil
        head = (head + 1) % capacity
        storedCount -= 1
        return value
    }

    public func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    public func discard() {
        lock.lock()
        for index in values.indices { values[index] = nil }
        head = 0
        tail = 0
        storedCount = 0
        closed = true
        lock.unlock()
    }
}
