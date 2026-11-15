import Foundation

/// Finds the CrossOver `.cxlog` that is actually receiving Metal HUD lines for
/// the selected process. CrossOver may rename the file (`zzz 2.cxlog`), so the
/// bottle name alone is not evidence that a log belongs to this run.
public enum CrossOverHUDLogLocator {
    public static func defaultDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Logs/CrossOver", isDirectory: true)
    }

    /// A deleted `.cxlog` can still be written through an open descriptor. It
    /// has no directory entry, so opening it by path is impossible; the user
    /// must restart the game to let CrossOver create a visible log.
    public static func unlinkedLog(for target: ProcessIdentity,
                                   lsofPath: String = "/usr/sbin/lsof") -> URL? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: lsofPath)
        process.arguments = ["-p", String(target.pid), "-F", "n"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(2)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { process.terminate() }
        guard let data = try? pipe.fileHandleForReading.readToEnd(),
              let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") where line.hasPrefix("n") {
            let path = String(line.dropFirst())
            guard path.lowercased().hasSuffix(".cxlog") else { continue }
            guard !FileManager.default.fileExists(atPath: path) else { continue }
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public static func activeLog(for target: ProcessIdentity,
                                 directory: URL = defaultDirectory(),
                                 now: Date = Date(),
                                 maxAge: TimeInterval = 600,
                                 tailBytes: UInt64 = 2 * 1_024 * 1_024) -> URL? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        let logs = contents.filter { $0.pathExtension.lowercased() == "cxlog" }.sorted { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            let right = (try? rhs.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            return left > right
        }
        for url in logs {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard let modified = values?.contentModificationDate, now.timeIntervalSince(modified) <= maxAge else { continue }
            guard let size = values?.fileSize, size > 0 else { continue }
            let start = max(0, Int64(size) - Int64(min(UInt64(size), tailBytes)))
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            do { try handle.seek(toOffset: UInt64(start)) } catch { continue }
            guard let data = try? handle.readToEnd(),
                  let text = String(data: data, encoding: .utf8) else { continue }
            var matches = 0
            for line in text.split(separator: "\n") {
                guard line.contains("metal-HUD:"),
                      let pid = HUDLogFollower.taggedPID(in: String(line)),
                      pid == target.pid else { continue }
                matches += 1
            }
            // Two HUD lines prove a live stream. A single line is enough when
            // the file itself was modified seconds ago: CrossOver can leave
            // several megabytes of Wine output between HUD lines, so a 2 MiB
            // tail may contain only the newest second.
            if matches >= 2 { return url }
            if matches == 1, now.timeIntervalSince(modified) <= 5 { return url }
        }
        return nil
    }
}
