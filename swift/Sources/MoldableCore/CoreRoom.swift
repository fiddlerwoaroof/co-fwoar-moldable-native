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
/// Every core has its room: a session has one for what a hand does and one for the graph and
/// its drawings (`Session.room`, `Session.graph`), each on its thread and in a JavaScript
/// machine of its own (two contexts of one machine share its lock). `another` makes the second.
public actor CoreRoom {
    /// (Unsafe only so that `deinit` can hand it to the thread; nothing but `ask` calls it.)
    private nonisolated(unsafe) let core: Core
    /// What the host is to answer: one for all the rooms made of one another.
    private nonisolated let host: Host
    /// How much of it this core has been told.
    private var told = 0
    /// (Last, so that it is let go of after the core is, and ends with the last of it: `deinit`.)
    private nonisolated let thread: CoreThread

    public nonisolated var unownedExecutor: UnownedSerialExecutor { thread.asUnownedSerialExecutor() }

    public init(_ core: sending Core) {
        self.init(core, host: Host(script: core.script, answers: core.host), name: "co.fwoar.moldable.core")
    }

    private init(_ core: sending Core, host: Host, name: String) {
        self.core = core
        self.host = host
        self.thread = CoreThread(name: name)
    }

    /// The engine is let go of on its own thread (a large heap takes a while to free), not on
    /// whichever the last to hold the room was: the main one, as like as not.
    deinit {
        nonisolated(unsafe) let core = core  // (the room is gone: what is kept is the core)
        thread.last { withExtendedLifetime(core) {} }
    }

    /// A core of the same script, on a thread of its own (called `name`) and with nothing
    /// loaded in it, that is answered by the same host: what either room is told to answer
    /// (`provide`) the other answers too. Its engine starts with the first thing asked of it.
    public nonisolated func another(name: String) -> CoreRoom {
        CoreRoom(Core(script: host.script, host: host.answers), host: host, name: name)
    }

    /// Ask the core: as many calls as `body` makes, with none of anybody else's between.
    public func ask<T: Sendable>(_ body: @Sendable (Core) throws -> T) throws -> T {
        try Task.checkCancellation()
        for (name, answer) in host.said(since: &told) { core.provide(name, answer) }
        return try body(core)
    }

    /// Answer the core's host object (`Core.provide`): whatever is asked after this finds it.
    public nonisolated func provide(_ name: String, _ answer: @escaping Core.Host) { host.provide(name, answer) }

    /// What some rooms are made of and answer by.
    private final class Host: Sendable {
        let script: @Sendable () throws -> String
        /// What the first core was made with.
        let answers: [String: Core.Host]
        /// What was said since, the latest last.
        private let provided = OSAllocatedUnfairLock<[(name: String, answer: Core.Host)]>(initialState: [])

        init(script: @escaping @Sendable () throws -> String, answers: [String: Core.Host]) {
            self.script = script
            self.answers = answers
        }

        func provide(_ name: String, _ answer: @escaping Core.Host) { provided.withLock { $0.append((name, answer)) } }

        func said(since told: inout Int) -> ArraySlice<(name: String, answer: Core.Host)> {
            let all = provided.withLock { $0 }
            defer { told = all.count }
            return all[told...]
        }
    }
}

/// A room is itself alone.
extension CoreRoom: Equatable {
    public static func == (a: CoreRoom, b: CoreRoom) -> Bool { a === b }
}
