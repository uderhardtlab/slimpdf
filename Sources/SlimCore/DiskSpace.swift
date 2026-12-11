import Foundation

public enum DiskSpace {
    /// Slim needs room for the unpacked original, the new media and the rebuilt file.
    public static func isEnough(inputBytes: Int64, availableBytes: Int64) -> Bool {
        let (needed, overflow) = inputBytes.multipliedReportingOverflow(by: 3)
        return !overflow && availableBytes >= needed
    }

    public static func check(inputBytes: Int64, at folder: URL) throws {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let available = values?.volumeAvailableCapacityForImportantUsage ?? Int64(values?.volumeAvailableCapacity ?? 0)
        if !isEnough(inputBytes: inputBytes, availableBytes: available) {
            let (needed, overflow) = inputBytes.multipliedReportingOverflow(by: 3)
            throw SlimError.notEnoughDiskSpace(needed: overflow ? Int64.max : needed)
        }
    }
}
