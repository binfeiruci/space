import Darwin
import Foundation

struct TerminalProcessState: Sendable, Equatable {
    let name: String
    let workingDirectory: String?
}

nonisolated protocol TerminalProcessInspecting: Sendable {
    func processStates(
        for requests: [TerminalProcessInspector.Request]
    ) async -> [UUID: TerminalProcessState]
}

enum TerminalRuntimeMonitoringPolicy {
    static func interval(
        applicationIsActive: Bool,
        sidebarIsVisible: Bool
    ) -> Duration {
        if !applicationIsActive { return .seconds(1) }
        return sidebarIsVisible ? .milliseconds(250) : .milliseconds(750)
    }
}

actor TerminalProcessInspector: TerminalProcessInspecting {
    private var ttyDeviceByName: [String: UInt64] = [:]

    nonisolated struct Request: Sendable {
        let sessionID: UUID
        let processGroupID: pid_t
        let ttyName: String
    }

    nonisolated struct ProcessSnapshot: Sendable {
        let processID: pid_t
        let parentProcessID: pid_t
        let processGroupID: pid_t
        let ttyDevice: UInt64?
        let name: String

        init(
            processID: pid_t,
            parentProcessID: pid_t,
            processGroupID: pid_t,
            ttyDevice: UInt64?,
            name: String
        ) {
            self.processID = processID
            self.parentProcessID = parentProcessID
            self.processGroupID = processGroupID
            self.ttyDevice = ttyDevice
            self.name = name
        }
    }

    private struct ProcessGroup: Hashable {
        let id: pid_t
        let ttyDevice: UInt64
    }

    private struct ProcessIdentitySnapshot {
        let processID: pid_t
        let parentProcessID: pid_t
        let processGroupID: pid_t
        let ttyDevice: UInt64?
    }

    func processStates(
        for requests: [Request]
    ) -> [UUID: TerminalProcessState] {
        guard !requests.isEmpty else { return [:] }

        let identitiesByGroup = Dictionary(grouping: processIdentitySnapshots()) {
            ProcessGroup(id: $0.processGroupID, ttyDevice: $0.ttyDevice ?? 0)
        }
        var processNameByID: [pid_t: String] = [:]
        var statesBySessionID: [UUID: TerminalProcessState] = [:]

        for request in requests {
            guard let process = foregroundProcess(
                for: request,
                identitiesByGroup: identitiesByGroup,
                processNameByID: &processNameByID
            ) else { continue }
            statesBySessionID[request.sessionID] = TerminalProcessState(
                name: process.name,
                workingDirectory: workingDirectory(for: process.processID)
            )
        }
        return statesBySessionID
    }

    private func foregroundProcess(
        for request: Request,
        identitiesByGroup: [ProcessGroup: [ProcessIdentitySnapshot]],
        processNameByID: inout [pid_t: String]
    ) -> ProcessSnapshot? {
        guard let ttyDevice = ttyDevice(for: request.ttyName) else {
            return nil
        }
        return Self.resolveForegroundProcess(
            processGroupID: request.processGroupID,
            ttyDevice: ttyDevice,
            processes: processSnapshots(
                processGroupID: request.processGroupID,
                ttyDevice: ttyDevice,
                identities: identitiesByGroup[
                    ProcessGroup(id: request.processGroupID, ttyDevice: ttyDevice)
                ] ?? [],
                processNameByID: &processNameByID
            )
        )
    }

    nonisolated static func resolveForegroundProcess(
        processGroupID: pid_t,
        ttyDevice: UInt64,
        processes: [ProcessSnapshot]
    ) -> ProcessSnapshot? {
        guard processGroupID > 0 else { return nil }
        let candidates = processes.filter {
            $0.processGroupID == processGroupID
                && $0.ttyDevice == ttyDevice
        }
        guard !candidates.isEmpty else { return nil }

        let processByID = Dictionary(
            uniqueKeysWithValues: processes.map { ($0.processID, $0) }
        )
        let selected: ProcessSnapshot
        if let leader = candidates.first(where: {
            $0.processID == processGroupID
        }), leader.name != "login", !leader.name.isEmpty {
            selected = leader
        } else {
            let usableCandidates = candidates.filter {
                $0.name != "login" && !$0.name.isEmpty
            }
            guard let candidate = usableCandidates.max(by: { lhs, rhs in
                let lhsDepth = processDepth(lhs, processByID: processByID)
                let rhsDepth = processDepth(rhs, processByID: processByID)
                if lhsDepth == rhsDepth {
                    return lhs.processID < rhs.processID
                }
                return lhsDepth < rhsDepth
            }) else { return nil }
            selected = candidate
        }

        // Child PTYs may belong to a server's clients, rather than this tab.
        // Only the foreground group on the requested TTY represents this tab.
        return selected
    }

    nonisolated private static func processDepth(
        _ process: ProcessSnapshot,
        processByID: [pid_t: ProcessSnapshot]
    ) -> Int {
        var depth = 0
        var parentProcessID = process.parentProcessID
        var visited = Set([process.processID])
        while parentProcessID > 0,
              !visited.contains(parentProcessID),
              let parent = processByID[parentProcessID] {
            visited.insert(parentProcessID)
            depth += 1
            parentProcessID = parent.parentProcessID
        }
        return depth
    }

    private func ttyDevice(for ttyName: String) -> UInt64? {
        if let cached = ttyDeviceByName[ttyName] {
            return cached
        }
        var fileStatus = stat()
        guard Darwin.lstat(ttyName, &fileStatus) == 0 else { return nil }
        let device = UInt64(fileStatus.st_rdev)
        ttyDeviceByName[ttyName] = device
        return device
    }

    private func processSnapshots(
        processGroupID: pid_t,
        ttyDevice: UInt64,
        identities: [ProcessIdentitySnapshot],
        processNameByID: inout [pid_t: String]
    ) -> [ProcessSnapshot] {
        identities.compactMap { process in
            guard process.processGroupID == processGroupID,
                  process.ttyDevice == ttyDevice
            else { return nil }
            return ProcessSnapshot(
                processID: process.processID,
                parentProcessID: process.parentProcessID,
                processGroupID: process.processGroupID,
                ttyDevice: process.ttyDevice,
                name: cachedProcessName(
                    for: process.processID,
                    cache: &processNameByID
                )
            )
        }
    }

    private func cachedProcessName(
        for processID: pid_t,
        cache: inout [pid_t: String]
    ) -> String {
        if let cached = cache[processID] {
            return cached
        }
        let name = processName(for: processID) ?? ""
        cache[processID] = name
        return name
    }

    private func processIdentitySnapshots() -> [ProcessIdentitySnapshot] {
        let entries = processEntries()
        return entries.compactMap {
            entry -> ProcessIdentitySnapshot? in
            let processID = entry.kp_proc.p_pid
            let ttyDevice = entry.kp_eproc.e_tdev
            guard processID > 0 else { return nil }
            return ProcessIdentitySnapshot(
                processID: processID,
                parentProcessID: entry.kp_eproc.e_ppid,
                processGroupID: entry.kp_eproc.e_pgid,
                ttyDevice: ttyDevice >= 0 ? UInt64(ttyDevice) : nil
            )
        }
    }

    private func processEntries() -> [kinfo_proc] {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        let stride = MemoryLayout<kinfo_proc>.stride
        // Processes can start between the size query and the read.
        for _ in 0 ..< 3 {
            var byteCount = 0
            guard sysctl(&query, u_int(query.count), nil, &byteCount, nil, 0) == 0,
                  byteCount >= stride else { return [] }
            let count = byteCount / stride
            var entries = [kinfo_proc](
                repeating: kinfo_proc(), count: count + max(count / 4, 16)
            )
            byteCount = entries.count * stride
            let result = entries.withUnsafeMutableBytes { buffer in
                sysctl(&query, u_int(query.count), buffer.baseAddress, &byteCount, nil, 0)
            }
            if result == 0 {
                entries.removeLast(entries.count - min(entries.count, byteCount / stride))
                return entries
            }
            guard errno == ENOMEM else { return [] }
        }
        return []
    }

    private func processName(for processID: pid_t) -> String? {
        var pathBuffer = [UInt8](repeating: 0, count: 4096)
        let pathLength = proc_pidpath(
            processID,
            &pathBuffer,
            UInt32(pathBuffer.count)
        )
        if pathLength > 0 {
            let path = String(
                decoding: pathBuffer.prefix(Int(pathLength)),
                as: UTF8.self
            )
            let name = URL(fileURLWithPath: path).lastPathComponent
            if !name.isEmpty { return name }
        }

        var nameBuffer = [CChar](repeating: 0, count: 256)
        let nameLength = proc_name(
            processID,
            &nameBuffer,
            UInt32(nameBuffer.count)
        )
        guard nameLength > 0 else { return nil }
        return String(cString: nameBuffer)
    }

    private func workingDirectory(for processID: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let infoSize = MemoryLayout<proc_vnodepathinfo>.stride
        guard proc_pidinfo(
            processID,
            PROC_PIDVNODEPATHINFO,
            0,
            &info,
            Int32(infoSize)
        ) == Int32(infoSize) else { return nil }

        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) { pointer in
            pointer.withMemoryRebound(
                to: CChar.self,
                capacity: Int(MAXPATHLEN)
            ) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }
}
