import Foundation

/// Turns on the main actor, in the order they are asked for: one who waits for the core in a
/// turn is done before the next begins (two quick taps, two steps of the arrow keys). Never
/// taken inside another: that would wait for itself.
@MainActor
final class Turns {
    private var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func take<T: Sendable>(_ body: @MainActor () async throws -> T) async rethrows -> T {
        if taken {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            taken = true
        }
        defer {
            // (handed over, not let go: one who asks meanwhile waits behind those waiting)
            if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() }
        }
        return try await body()
    }
}

extension Session {
    /// Do something that asks the core and then changes what is held by its answer, in its
    /// turn: after whatever was begun before it, before whatever is begun after.
    public func inTurn<T: Sendable>(_ body: @MainActor () async throws -> T) async rethrows -> T { try await turns.take(body) }
}
