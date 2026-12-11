import Foundation

struct ProcessOutput: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: Data
}

enum ProcessRunnerError: Error, Sendable {
    case launchFailed(String)
    case timedOut(seconds: Int)
    case cancelled
}

/// Runs a subprocess without a shell, draining stdout and stderr concurrently BEFORE waiting for exit
/// so outputs larger than the 64 KB pipe buffer can never deadlock. Enforces a hard timeout and cancellation.
enum ProcessRunner {
    static func run(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        timeoutSeconds: Int = 20
    ) async throws -> ProcessOutput {
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        final class PipeAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            func append(_ chunk: Data) {
                guard !chunk.isEmpty else { return }
                lock.withLock { data.append(chunk) }
            }
            func finish(_ trailing: Data) -> Data {
                lock.withLock {
                    if !trailing.isEmpty { data.append(trailing) }
                    return data
                }
            }
        }

        let outAcc = PipeAccumulator()
        let errAcc = PipeAccumulator()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            outAcc.append(handle.availableData)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            errAcc.append(handle.availableData)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                final class Gate: @unchecked Sendable {
                    private let lock = NSLock()
                    private var resumed = false
                    func claim() -> Bool {
                        lock.withLock {
                            if resumed { return false }
                            resumed = true
                            return true
                        }
                    }
                }
                let gate = Gate()

                let cleanupPipes: @Sendable () -> (Data, Data) = {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    let outRest = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let errRest = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    return (outAcc.finish(outRest), errAcc.finish(errRest))
                }

                let timeoutTask = Task<Void, Never> {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    if process.isRunning {
                        process.terminate()
                    }
                    if gate.claim() {
                        _ = cleanupPipes()
                        continuation.resume(throwing: ProcessRunnerError.timedOut(seconds: timeoutSeconds))
                    }
                }

                process.terminationHandler = { finishedProcess in
                    timeoutTask.cancel()
                    if gate.claim() {
                        let (stdout, stderr) = cleanupPipes()
                        continuation.resume(
                            returning: ProcessOutput(
                                status: finishedProcess.terminationStatus,
                                stdout: stdout,
                                stderr: stderr
                            )
                        )
                    }
                }

                do {
                    try process.run()
                } catch {
                    timeoutTask.cancel()
                    if gate.claim() {
                        _ = cleanupPipes()
                        continuation.resume(throwing: ProcessRunnerError.launchFailed(error.localizedDescription))
                    }
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }
}
