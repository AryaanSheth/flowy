import Darwin
import Foundation

enum ConfigBackup {
    enum Invalid: LocalizedError {
        case settings

        var errorDescription: String? {
            "Not a supported Flowy settings backup. No settings were changed."
        }
    }

    static func read(from url: URL) throws -> AppConfig {
        let limit = 4 * 1024 * 1024
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Invalid.settings
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit,
              let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              !fields.isEmpty, hasUniqueObjectNames(in: data) else { throw Invalid.settings }

        let keys = Set(AppConfig.CodingKeys.allCases.map(\.rawValue))
        let optionalKeys: Set<String> = ["activeToneID", "inputDevice", "recognitionLocaleIdentifier", "selectedMode"]
        guard Set(fields.keys).isSubset(of: keys),
              fields.keys.contains(where: { $0 != "schemaVersion" }),
              fields.allSatisfy({ !($0.value is NSNull) || optionalKeys.contains($0.key) }),
              let config = try? JSONDecoder().decode(AppConfig.self, from: data),
              (1...AppConfig.currentSchemaVersion).contains(config.schemaVersion) else {
            throw Invalid.settings
        }
        return config.sanitized()
    }

    private static func hasUniqueObjectNames(in data: Data) -> Bool {
        guard let bytes = jsonUTF8(data) else { return false }
        let decoder = JSONDecoder()
        var namesByObject: [Set<String>] = []
        var index = 0
        // Foundation has already validated the structure but collapsed duplicate names.
        // In the original JSON, only member names are strings followed by a colon.
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch byte {
            case 0x7B: // {
                namesByObject.append([])
            case 0x7D: // }
                guard !namesByObject.isEmpty else { return false }
                namesByObject.removeLast()
            case 0x22: // "
                let start = index
                var escaped = false
                while index < bytes.count, bytes[index] != 0x22 {
                    if bytes[index] == 0x5C { // \
                        escaped = true
                        index += 1
                    }
                    index += 1
                }
                guard index < bytes.count else { return false }
                let end = index
                index += 1
                while index < bytes.count,
                      bytes[index] == 0x20 || bytes[index] == 0x09 || bytes[index] == 0x0A || bytes[index] == 0x0D {
                    index += 1
                }
                guard index < bytes.count, bytes[index] == 0x3A else { continue }
                guard !namesByObject.isEmpty else { return false }
                let name: String
                if escaped {
                    guard let decoded = try? decoder.decode(String.self, from: Data(bytes[(start - 1)...end])) else {
                        return false
                    }
                    name = decoded
                } else {
                    name = String(decoding: bytes[start..<end], as: UTF8.self)
                }
                guard namesByObject[namesByObject.count - 1].insert(name).inserted else { return false }
            default: break
            }
        }
        return namesByObject.isEmpty
    }

    private static func jsonUTF8(_ data: Data) -> [UInt8]? {
        // The existing decoders also accept UTF-16/32. Identify them by the BOM
        // or the zero bytes around the initial ASCII whitespace or opening brace.
        let prefix = Array(data.prefix(4))
        guard prefix.count == 4 else { return Array(data) }
        let encoding: String.Encoding
        if prefix[0] == 0, prefix[1] == 0 {
            encoding = .utf32BigEndian
        } else if prefix[2] == 0, prefix[3] == 0 {
            encoding = .utf32LittleEndian
        } else if prefix[0] == 0 || prefix.starts(with: [0xFE, 0xFF]) {
            encoding = .utf16BigEndian
        } else if prefix[1] == 0 || prefix.starts(with: [0xFF, 0xFE]) {
            encoding = .utf16LittleEndian
        } else {
            return Array(data)
        }
        return String(data: data, encoding: encoding).map { Array($0.utf8) }
    }

    static func write(_ config: AppConfig, to url: URL) throws {
        let data = try JSONEncoder.flowy.encode(config.sanitized())
        try LocalPrivateFile.write(data, to: url, replacing: false)
    }
}

enum LocalPrivateFile {
    static func write(_ data: Data, to url: URL, replacing: Bool) throws {
        let fm = FileManager.default
        let staging = url.deletingLastPathComponent().appendingPathComponent(".flowy-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let file = staging.appendingPathComponent("data")
        try data.write(to: file)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        // Publish only complete bytes. A backup must not replace an existing file,
        // including the live config or a symbolic link to it.
        let result = replacing ? rename(file.path, url.path) : link(file.path, url.path)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
