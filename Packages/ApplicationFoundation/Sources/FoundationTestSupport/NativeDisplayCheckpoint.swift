//
//  NativeDisplayCheckpoint.swift
//  MediaVault
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//

import QuartzCore
import UIKit

/// Waits for observable UIKit state on real display frames.
@MainActor
public enum NativeDisplayCheckpoint {
    /// Returns the first value observed before the watchdog expires.
    public static func wait<Value>(
        timeout: Duration,
        sample: () -> Value?,
    ) async -> Value? {
        if let value = sample() {
            return value
        }

        let frames = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let target = DisplayTarget(continuation: frames.continuation)
        let link = CADisplayLink(target: target, selector: #selector(DisplayTarget.frame))
        link.add(to: .main, forMode: .common)
        let watchdog = Task {
            do {
                try await Task.sleep(for: timeout)
                frames.continuation.finish()
            } catch is CancellationError {
                return
            } catch {
                frames.continuation.finish()
            }
        }
        defer {
            watchdog.cancel()
            link.invalidate()
        }

        for await _ in frames.stream {
            if let value = sample() {
                return value
            }
        }
        return nil
    }

    /// Waits for a display callback after the caller schedules UIKit work.
    public static func nextFrame(timeout: Duration = .seconds(1)) async -> Bool {
        var sampled = false
        return await wait(timeout: timeout) {
            defer { sampled = true }
            return sampled ? true : nil
        } == true
    }

    private final class DisplayTarget: NSObject {
        let continuation: AsyncStream<Void>.Continuation

        init(continuation: AsyncStream<Void>.Continuation) {
            self.continuation = continuation
        }

        @objc func frame() {
            continuation.yield(())
        }
    }
}
