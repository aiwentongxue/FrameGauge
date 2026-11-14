import Darwin
import Foundation

/// A separate process keeps the game's stderr pipe open after FrameGauge exits.
/// Its regular output file uses O_APPEND, so a bounded truncate cannot make a
/// subsequent write jump to the pre-truncate offset and create a sparse file.
struct FrameGaugeHUDRelay {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 4, let ownerPID = pid_t(args[3]) else { exit(2) }
        let logPath = args[1]
        let activePath = args[2]
        let generationPath = logPath + ".generation"
        let maximumBytes: off_t = args.count > 4 ? max(65_536, off_t(args[4]) ?? 8_388_608) : 8_388_608
        var output = open(logPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard output >= 0 else { exit(3) }
        var generation = 0
        var buffer = [UInt8](repeating: 0, count: 65_536)

        func discardLog() {
            if output >= 0 { close(output); output = -1 }
            unlink(logPath)
            unlink(generationPath)
        }
        defer {
            discardLog()
            unlink(activePath)
        }
        while true {
            if getppid() != ownerPID { unlink(activePath) }
            if access(activePath, F_OK) != 0 { discardLog() }
            var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, 1000)
            if ready < 0 && errno == EINTR { continue }
            if ready <= 0 { continue }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; break }
            guard output >= 0 else { continue }
            var info = stat()
            if fstat(output, &info) != 0 { discardLog(); continue }
            if info.st_size + off_t(count) > maximumBytes {
                if ftruncate(output, 0) != 0 { discardLog(); continue }
                generation += 1
                try? Data(String(generation).utf8).write(to: URL(fileURLWithPath: generationPath), options: .atomic)
            }
            var written = 0
            while written < count {
                let result = buffer.withUnsafeBytes { bytes in
                    Darwin.write(output, bytes.baseAddress!.advanced(by: written), count - written)
                }
                if result < 0 && errno == EINTR { continue }
                if result <= 0 { discardLog(); break }
                written += result
            }
        }
    }
}

FrameGaugeHUDRelay.main()
