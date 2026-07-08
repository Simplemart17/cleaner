import Foundation

#if os(iOS)
import os
#endif

/// Memory and load statistics. On macOS this reads Mach host statistics for a
/// full breakdown; on iOS only coarse, sandbox-permitted values are available.
struct MemorySnapshot {
    var totalBytes: UInt64
    var freeBytes: UInt64 = 0
    var activeBytes: UInt64 = 0
    var inactiveBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    var internalBytes: UInt64 = 0
    var purgeableBytes: UInt64 = 0
    var externalBytes: UInt64 = 0
    var swapUsedBytes: UInt64 = 0
    var swapTotalBytes: UInt64 = 0

    /// Anonymous memory apps are actually holding — what Activity Monitor
    /// calls "App Memory". (`active` would overcount by including file cache.)
    var appBytes: UInt64 { internalBytes > purgeableBytes ? internalBytes - purgeableBytes : 0 }
    /// File-backed pages the system can drop instantly.
    var cachedBytes: UInt64 { externalBytes + purgeableBytes }
    var usedBytes: UInt64 { appBytes + wiredBytes + compressedBytes }
    var fractionUsed: Double {
        totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0
    }

    /// Heuristic pressure label derived from how much of RAM is compressed or
    /// swapped. Mirrors the intuition of Activity Monitor's pressure graph.
    var pressureLabel: String {
        let compressedFraction = totalBytes > 0 ? Double(compressedBytes) / Double(totalBytes) : 0
        if swapUsedBytes > 2_000_000_000 || compressedFraction > 0.30 { return "Critical" }
        if swapUsedBytes > 500_000_000 || compressedFraction > 0.15 { return "Elevated" }
        return "Normal"
    }
}

struct ProcessSample: Identifiable {
    let pid: Int32
    let name: String
    let residentBytes: Int64
    let cpuPercent: Double
    var id: Int32 { pid }
}

enum SystemStats {
    static var physicalMemory: UInt64 { ProcessInfo.processInfo.physicalMemory }

    static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static var processorCount: Int { ProcessInfo.processInfo.activeProcessorCount }

    static var thermalStateDescription: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious — system is throttling"
        case .critical: return "Critical — system is heavily throttled"
        @unknown default: return "Unknown"
        }
    }

    static func loadAverages() -> (one: Double, five: Double, fifteen: Double)? {
        var loads = [Double](repeating: 0, count: 3)
        guard getloadavg(&loads, 3) == 3 else { return nil }
        return (loads[0], loads[1], loads[2])
    }

#if os(iOS)
    /// Memory the system would allow this app to allocate right now.
    static func availableToApp() -> UInt64 {
        UInt64(os_proc_available_memory())
    }
#endif

#if os(macOS)
    static func memorySnapshot() -> MemorySnapshot {
        var snapshot = MemorySnapshot(totalBytes: physicalMemory)

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let page = UInt64(pageSize)
            snapshot.freeBytes = UInt64(stats.free_count) * page
            snapshot.activeBytes = UInt64(stats.active_count) * page
            snapshot.inactiveBytes = UInt64(stats.inactive_count) * page
            snapshot.wiredBytes = UInt64(stats.wire_count) * page
            snapshot.compressedBytes = UInt64(stats.compressor_page_count) * page
            snapshot.internalBytes = UInt64(stats.internal_page_count) * page
            snapshot.purgeableBytes = UInt64(stats.purgeable_count) * page
            snapshot.externalBytes = UInt64(stats.external_page_count) * page
        }

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            snapshot.swapUsedBytes = swap.xsu_used
            snapshot.swapTotalBytes = swap.xsu_total
        }
        return snapshot
    }

    /// Never-kill list: killing these logs the user out or panics the kernel.
    private static let protectedProcessNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "logind",
        "SystemUIServer", "Dock", "Finder", "coreaudiod", "cfprefsd",
        "mds", "mds_stores", "opendirectoryd", "securityd", "syslogd",
    ]

    enum QuitResult { case ok, protected, failed }

    /// Sends SIGTERM (graceful) or SIGKILL (force) to a process, refusing the
    /// handful whose death would take down the session or the kernel.
    static func quit(pid: Int32, name: String, force: Bool) -> QuitResult {
        guard pid > 1, !protectedProcessNames.contains(name) else { return .protected }
        let result = kill(pid, force ? SIGKILL : SIGTERM)
        if result == 0 { return .ok }
        // ESRCH = already gone, which is the outcome we wanted.
        return errno == ESRCH ? .ok : .failed
    }

    /// Samples the heaviest processes by resident memory using `ps`, the same
    /// data Activity Monitor shows. Requires a non-sandboxed build.
    static func topProcesses(limit: Int = 15) -> [ProcessSample] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Acmo", "pid=,rss=,%cpu=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8) else { return [] }

        var samples: [ProcessSample] = []
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 4,
                  let pid = Int32(parts[0]),
                  let rssKB = Int64(parts[1]),
                  let cpu = Double(parts[2]) else { continue }
            let command = parts[3...].joined(separator: " ")
            let name = (command as NSString).lastPathComponent
            samples.append(ProcessSample(
                pid: pid, name: name, residentBytes: rssKB * 1024, cpuPercent: cpu
            ))
            if samples.count >= limit { break }
        }
        return samples
    }
#endif
}
