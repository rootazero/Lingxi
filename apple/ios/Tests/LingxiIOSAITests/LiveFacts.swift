import LingxiIOSAI

@MainActor final class LiveFacts {
    var now: UInt64 = 100
    var current = context()
    var clockReads = 0
}
