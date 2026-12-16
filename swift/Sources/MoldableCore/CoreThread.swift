import Foundation
import os

/// The moldable main thread: a thread of its own for a core, beside the platform's, as an
/// actor's executor. What is given to it runs one at a time, in the order it was given —
/// two taps are two calls in the order of the taps — and never on a thread of the shared
/// pool, which a call into JavaScript (it cannot be interrupted) would hold.
///
/// Its stack is as large as a Mac's main thread's (the core's recursion over a deep tree
/// does not fit in the half megabyte a thread is given), and it runs a run loop: the
/// engine's collector keeps its timers on the loop of the thread the engine began on.
final class CoreThread: SerialExecutor {
    static let stackSize = 8 << 20

    private struct Held {
        /// Each job with the executor it runs on, which it keeps until it has run.
        var jobs: [(UnownedJob, CoreThread)] = []
        var loop: CFRunLoop?
        var ended = false
        var last: (() -> Void)?
    }

    /// What the thread and whoever gives it work share. The thread holds this and not the
    /// executor, so the last core let go of ends its thread.
    private final class Work: Sendable {
        // (a run loop may be woken from any thread; nothing else is asked of it here)
        private let held = OSAllocatedUnfairLock<Held>(uncheckedState: Held())

        /// Give the thread something to look at, and wake it.
        func change(_ body: (inout Held) -> Void) {
            let loop = held.withLockUnchecked { held -> CFRunLoop? in
                body(&held)
                return held.loop
            }
            guard let loop else { return }  // (not begun yet: it looks when it does)
            // (a block does not end a run of the loop by itself: it stops it, so the thread
            // looks at what it was given)
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
            CFRunLoopWakeUp(loop)
        }

        /// The thread's life: every job given, then the run loop until there are more.
        func live() {
            held.withLockUnchecked { $0.loop = CFRunLoopGetCurrent() }
            // (a loop with nothing in it returns at once: a port that is never sent to)
            RunLoop.current.add(NSMachPort(), forMode: .default)
            while true {
                let (jobs, ended) = held.withLockUnchecked { held in
                    defer { held.jobs = [] }
                    return (held.jobs, held.ended)
                }
                for (job, executor) in jobs {
                    autoreleasepool { job.runSynchronously(on: executor.asUnownedSerialExecutor()) }
                }
                if ended, jobs.isEmpty {
                    let last = held.withLockUnchecked { held in
                        defer { held.last = nil }
                        return held.last
                    }
                    autoreleasepool { last?() }
                    return
                }
                if jobs.isEmpty { CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false) }
            }
        }
    }

    private let work = Work()

    init(name: String = "co.fwoar.moldable.core") {
        let work = work
        let thread = Thread { work.live() }
        thread.name = name
        thread.stackSize = CoreThread.stackSize
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    deinit { work.change { $0.ended = true } }

    /// Have something done when the thread has nothing more to do, before it ends.
    func last(_ body: sending @escaping () -> Void) { work.change { $0.last = body } }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        work.change { $0.jobs.append((job, self)) }
    }

    func asUnownedSerialExecutor() -> UnownedSerialExecutor { UnownedSerialExecutor(ordinary: self) }
}
