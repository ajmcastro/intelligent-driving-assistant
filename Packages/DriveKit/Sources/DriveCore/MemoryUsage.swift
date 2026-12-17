import Darwin

/// How much memory this process uses, and (on iOS) how much more it may use before being ended.
///
/// iOS concept: `task_info` is the Mach kernel call behind Xcode's memory gauge; `phys_footprint` is
/// the figure Jetsam (iOS's out-of-memory killer) compares against the app's limit.
/// `os_proc_available_memory()` is the room left under that limit (iOS only).
public enum MemoryUsage {
    /// Physical footprint in MB; 0 if the kernel call fails.
    public static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// MB the app may still allocate before iOS ends it; nil off iOS (and 0 in the Simulator, which has no limit).
    public static func availableMB() -> Double? {
        #if os(iOS)
        Double(os_proc_available_memory()) / 1_048_576
        #else
        nil
        #endif
    }
}
