import Foundation
import IOKit

/// Persistent IOKit client for reading live hardware power and thermal telemetry from `AppleSMC`.
///
/// Uses the exact 80-byte C ABI layout required by `kSMCHandleYPCEvent` (selector 2) on Apple Silicon
/// and caches key metadata (`dataSize`, `dataType`) after the first lookup so each polling tick issues
/// only a single `kSMCReadKey` call per sensor.
final class SMCClient {
    private struct KeyVersion {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct PLimitData {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        var pad0: UInt8 = 0
        var pad1: UInt8 = 0
        var pad2: UInt8 = 0
    }

    private typealias RawBytes = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    )

    /// Exact 80-byte ABI match for AppleSMC's `SMCKeyData_t`.
    private struct KeyData {
        var key: UInt32 = 0
        var vers = KeyVersion()
        var padVers: UInt16 = 0
        var pLimitData = PLimitData()
        var keyInfo = KeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var padData: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: RawBytes = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private struct CachedKeyInfo {
        let code: UInt32
        let size: UInt32
        let type: String
    }

    private static let kSMCHandleYPCEvent: UInt32 = 2
    private static let kSMCReadKey: UInt8 = 5
    private static let kSMCGetKeyInfo: UInt8 = 9

    private var connection: io_connect_t = 0
    private var keyInfoCache: [String: CachedKeyInfo?] = [:]

    var isConnected: Bool { connection != 0 }

    init() {
        precondition(
            MemoryLayout<KeyData>.stride == 80,
            "SMC KeyData ABI layout must be exactly 80 bytes"
        )
        open()
    }

    deinit {
        close()
    }

    /// Opens (or re-opens) the `AppleSMC` user client connection.
    @discardableResult
    func open() -> Bool {
        close()
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSMC")
        )
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == kIOReturnSuccess else { return false }
        connection = conn
        return true
    }

    func close() {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    /// Reconnects to `AppleSMC`, clearing any cached key metadata (useful after system wake).
    func reconnect() {
        keyInfoCache.removeAll()
        open()
    }

    /// Reads an SMC floating-point / fixed-point sensor key as a `Double`.
    /// Returns `nil` if the key does not exist on this hardware or cannot be decoded.
    func readDouble(_ keyName: String) -> Double? {
        guard let (info, bytes) = readRaw(keyName) else { return nil }
        let sz = Int(info.size)
        switch info.type {
        case "flt " where sz == 4:
            let bits = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil

        case "ioft" where sz == 8:
            var raw: UInt64 = 0
            for i in 0..<8 {
                raw |= UInt64(bytes[i]) << (UInt64(i) * 8)
            }
            return Double(Int64(bitPattern: raw)) / 65536.0

        case "sp78" where sz == 2:
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0

        case "fpe2" where sz == 2:
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0

        case "ui16" where sz == 2:
            // Apple Silicon battery/telemetry 16-bit integer SMC keys (e.g. B0AV) are little-endian.
            let le = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
            return Double(le)

        case "si16" where sz == 2:
            // Apple Silicon signed 16-bit battery current (B0AC) is little-endian.
            let le = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
            return Double(Int16(bitPattern: le))

        case "ui32" where sz == 4:
            let be = (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            return Double(be)

        case "si32" where sz == 4:
            let be = (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            return Double(Int32(bitPattern: be))

        default:
            return nil
        }
    }

    private func readRaw(_ keyName: String) -> (CachedKeyInfo, [UInt8])? {
        if connection == 0 && !open() {
            return nil
        }

        let info: CachedKeyInfo
        if let cached = keyInfoCache[keyName] {
            guard let existing = cached else { return nil }
            info = existing
        } else {
            guard let resolved = fetchKeyInfo(keyName) else {
                keyInfoCache[keyName] = nil
                return nil
            }
            keyInfoCache[keyName] = resolved
            info = resolved
        }

        var input = KeyData()
        var output = KeyData()
        input.key = info.code
        input.keyInfo.dataSize = info.size
        input.data8 = Self.kSMCReadKey

        var outSize = MemoryLayout<KeyData>.stride
        let kr = IOConnectCallStructMethod(
            connection,
            Self.kSMCHandleYPCEvent,
            &input,
            MemoryLayout<KeyData>.stride,
            &output,
            &outSize
        )
        guard kr == kIOReturnSuccess, output.result == 0 else { return nil }

        let byteCount = min(Int(info.size), 32)
        let bytes: [UInt8] = withUnsafeBytes(of: output.bytes) {
            Array($0.prefix(byteCount))
        }
        return (info, bytes)
    }

    private func fetchKeyInfo(_ keyName: String) -> CachedKeyInfo? {
        guard keyName.utf8.count == 4 else { return nil }
        let code = Self.fourCC(keyName)
        var input = KeyData()
        var output = KeyData()
        input.key = code
        input.data8 = Self.kSMCGetKeyInfo

        var outSize = MemoryLayout<KeyData>.stride
        let kr = IOConnectCallStructMethod(
            connection,
            Self.kSMCHandleYPCEvent,
            &input,
            MemoryLayout<KeyData>.stride,
            &output,
            &outSize
        )
        guard kr == kIOReturnSuccess, output.result == 0, output.keyInfo.dataSize > 0 else {
            return nil
        }
        return CachedKeyInfo(
            code: code,
            size: output.keyInfo.dataSize,
            type: Self.fromFourCC(output.keyInfo.dataType)
        )
    }

    private static func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    private static func fromFourCC(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }
}
