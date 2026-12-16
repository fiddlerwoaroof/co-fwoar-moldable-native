import Foundation
import os

/// A core on a thread of its own: an actor whose executor is that thread (`CoreThread`), so
/// whatever is asked of the core — from the main actor, or from any other — is answered
/// off the asker's thread, one thing at a time and in the order it was asked.
///
/// A call into JavaScript cannot be interrupted. A task cancelled while what it asked
/// waits its turn is not answered (`CancellationError`); one cancelled during the call has
/// its answer, and whoever asked decides what it is worth by then.
///
/// Every core has its room, so a second one — a graph and its drawings here, gestures
/// and commands there — is a second room, on a thread of its own.
public actor CoreRoom {
    private nonisolated let thread: CoreThread
    private let core: Core
    /// What its host is to answer, said since the last call.
    private nonisolated let provided = OSAllocatedUnfairLock<[(name: String, answer: Core.Host)]>(initialState: [])

    public nonisolated var unownedExecutor: UnownedSerialExecutor { thread.asUnownedSerialExecutor() }

    public init(_ core: sending Core) {
        self.core = core
        self.thread = CoreThread()
    }

    /// Ask the core: as many calls as `body` makes, with none of anybody else's between.
    public func ask<T: Sendable>(_ body: @Sendable (Core) throws -> T) throws -> T {
        try Task.checkCancellation()
        let said = provided.withLock { provided in
            defer { provided = [] }
            return provided
        }
        for (name, answer) in said { core.provide(name, answer) }
        return try body(core)
    }

    /// Answer the core's host object (`Core.provide`): whatever is asked after this finds it.
    public nonisolated func provide(_ name: String, _ answer: @escaping Core.Host) {
        provided.withLock { $0.append((name, answer)) }
    }
}
