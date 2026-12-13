import Foundation

struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

func runProcess(
    executable: String,
    arguments: [String]
) async throws -> ProcessResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments

    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr

    do {
        try process.run()
    } catch {
        throw ServerControlError(
            summary: "Could not run system tool '\(URL(fileURLWithPath: executable).lastPathComponent)'.",
            code: "process_launch_failed",
            technicalDetail: "Launching \(executable) \(arguments.joined(separator: " ")) failed: \(error)"
        )
    }

    async let output = readStream(stdout.fileHandleForReading)
    async let errors = readStream(stderr.fileHandleForReading)
    let streams = await (output, errors)
    process.waitUntilExit()
    return ProcessResult(
        exitCode: process.terminationStatus,
        stdout: streams.0,
        stderr: streams.1
    )
}

private func readStream(_ stream: FileHandle) async -> String {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            let data = stream.readDataToEndOfFile()
            continuation.resume(returning: String(decoding: data, as: UTF8.self))
        }
    }
}
