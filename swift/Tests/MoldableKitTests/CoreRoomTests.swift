import XCTest
import os

@testable import MoldableCore

/// The core on its own thread: what is asked of it is answered there, one thing at a time
/// and in the order it was asked; what is cancelled before its turn is not answered.
@MainActor
final class CoreRoomTests: XCTestCase {
    func testACoreIsAskedOnAThreadOfItsOwnWithAStackAsLargeAsTheMacsMainThreads() async throws {
        let room = CoreRoom(Core())
        let (name, main, stack) = try await room.ask { _ in (Thread.current.name, Thread.isMainThread, Thread.current.stackSize) }
        XCTAssertEqual(name, "co.fwoar.moldable.core")
        XCTAssertFalse(main)
        XCTAssertGreaterThanOrEqual(stack, 8 << 20)
        // the same thread each time, and another for another core
        let one = try await room.ask { _ in pthread_mach_thread_np(pthread_self()) }
        let again = try await room.ask { _ in pthread_mach_thread_np(pthread_self()) }
        let other = try await CoreRoom(Core()).ask { _ in pthread_mach_thread_np(pthread_self()) }
        XCTAssertEqual(one, again)
        XCTAssertNotEqual(one, other)
    }

    func testWhatIsAskedIsAnsweredInTheOrderItWasAsked() async throws {
        let room = CoreRoom(Core())
        let answered = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let tasks = (0..<200).map { n in
            Task { @MainActor in
                try await room.ask { _ in
                    // (the first are the slowest: a later one does not go before them)
                    if n < 5 { usleep(2000) }
                    answered.withLock { $0.append(n) }
                }
            }
        }
        for task in tasks { try await task.value }
        XCTAssertEqual(answered.withLock { $0 }, Array(0..<200))
    }

    func testWhatIsCancelledBeforeItsTurnIsNotAnswered() async throws {
        let room = CoreRoom(Core())
        let (held, go) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let ran = OSAllocatedUnfairLock(initialState: false)
        let first = Task {
            try await room.ask { _ in
                held.signal()
                go.wait()
                return "done"
            }
        }
        await Task.detached { held.wait() }.value
        let second = Task { try await room.ask { _ in ran.withLock { $0 = true } } }
        await Task.yield()
        second.cancel()
        // a call begun is not interrupted: it has its answer
        first.cancel()
        go.signal()
        let done = try await first.value
        XCTAssertEqual(done, "done")
        do {
            try await second.value
            XCTFail("answered, though it was cancelled")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(ran.withLock { $0 })
    }

    func testACoresThreadEndsWithIt() async throws {
        weak var room: CoreRoom?
        let thread: Thread = try await {
            let made = CoreRoom(Core())
            room = made
            return try await made.ask { _ in UncheckedThread(thread: Thread.current) }.thread
        }()
        XCTAssertNil(room)
        for _ in 0..<200 where !thread.isFinished { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(thread.isFinished)
    }

    /// What frees a large heap is the core's thread, not whoever let go of it last.
    func testACoreIsLetGoOfOnItsOwnThread() async throws {
        final class Kept: Sendable {
            let freed: @Sendable (String) -> Void
            init(_ freed: @escaping @Sendable (String) -> Void) { self.freed = freed }
            deinit { freed(Thread.current.name ?? "") }
        }
        let freedOn = OSAllocatedUnfairLock<String?>(initialState: nil)
        do {
            let room: CoreRoom = {
                let kept = Kept { name in freedOn.withLock { $0 = name } }
                // (held by what its host answers)
                let core = Core()
                core.provide("kept") { _ in withExtendedLifetime(kept) { nil } }
                return CoreRoom(core)
            }()
            _ = try await room.ask { try $0.parseAddress("/a") }
        }
        for _ in 0..<200 where freedOn.withLock({ $0 }) == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(freedOn.withLock { $0 }, "co.fwoar.moldable.core")
    }

    private struct UncheckedThread: @unchecked Sendable { let thread: Thread }

    /// The main actor is free while the core works.
    func testTheMainActorIsFreeWhileTheCoreWorks() async throws {
        let room = CoreRoom(try Fixtures.core())
        let ((), held) = try await MainThreadWatch.watching {
            for doc in try Fixtures.documents() { _ = try await room.ask { try $0.panes(source: doc.source, state: doc.state) } }
        }
        XCTAssertEqual(held.filter { $0.what.hasPrefix("core ") }, [])
        // (and a call made on the main thread would be seen)
        let core = Core()
        let (_, seen) = try await MainThreadWatch.watching { try core.parseAddress("/a") }
        XCTAssertEqual(seen.map(\.what), ["core evaluate", "core parseAddress"])
    }
}
