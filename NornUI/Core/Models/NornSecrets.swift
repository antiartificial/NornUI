import Foundation

/// Response from `GET /api/v1/apps/{id}/secrets/status`.
/// Values are never returned by the server (write-only encrypted storage).
nonisolated struct NornSecretStatus: Codable, Equatable, Hashable, Sendable {
    var app: String
    var declared: [String]
    var encrypted: [String]
    var missingEncrypted: [String]
    var encryptedUndeclared: [String]
    var plainEnvWarnings: [String]
    var ok: Bool

    init(
        app: String,
        declared: [String] = [],
        encrypted: [String] = [],
        missingEncrypted: [String] = [],
        encryptedUndeclared: [String] = [],
        plainEnvWarnings: [String] = [],
        ok: Bool = true
    ) {
        self.app = app
        self.declared = declared
        self.encrypted = encrypted
        self.missingEncrypted = missingEncrypted
        self.encryptedUndeclared = encryptedUndeclared
        self.plainEnvWarnings = plainEnvWarnings
        self.ok = ok
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        app = try container.decode(String.self, forKey: .app)
        declared = try container.decodeIfPresent([String].self, forKey: .declared) ?? []
        encrypted = try container.decodeIfPresent([String].self, forKey: .encrypted) ?? []
        missingEncrypted = try container.decodeIfPresent([String].self, forKey: .missingEncrypted) ?? []
        encryptedUndeclared = try container.decodeIfPresent([String].self, forKey: .encryptedUndeclared) ?? []
        plainEnvWarnings = try container.decodeIfPresent([String].self, forKey: .plainEnvWarnings) ?? []
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? missingEncrypted.isEmpty
    }
}

/// Pure parser for `.env` secret blocks (`KEY=VALUE` lines).
nonisolated enum NornSecretEnvParser: Sendable {
    nonisolated enum ParseError: LocalizedError, Equatable, Sendable {
        case emptyInput
        case malformedLine(line: Int, content: String)
        case invalidKey(line: Int, key: String)

        var errorDescription: String? {
            switch self {
            case .emptyInput:
                "Enter at least one KEY=VALUE pair."
            case let .malformedLine(line, _):
                "Line \(line) must be in KEY=VALUE format."
            case let .invalidKey(line, key):
                key.isEmpty
                    ? "Line \(line) is missing a secret key name."
                    : "Line \(line) has an invalid key name “\(key)”. Use letters, digits, and underscores starting with a letter or underscore."
            }
        }
    }

    /// Validates `^[A-Za-z_][A-Za-z0-9_]*$`.
    static func isValidKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first else { return false }
        guard isASCIIAlpha(first) || first == "_" else { return false }
        return key.unicodeScalars.dropFirst().allSatisfy { scalar in
            isASCIIAlpha(scalar) || isASCIIDigit(scalar) || scalar == "_"
        }
    }

    /// Parses `.env`-formatted text into a key/value dictionary.
    /// - Ignores blank lines and `#` comments.
    /// - Strips optional `export ` prefix and matching outer single or double quotes.
    /// - Preserves `=` characters inside values.
    static func parse(_ input: String) throws -> [String: String] {
        var result: [String: String] = [:]
        let normalized = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        for (index, rawLine) in lines.enumerated() {
            let lineNumber = index + 1
            let trimmed = trimHorizontalWhitespace(rawLine)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            let assignment = stripExportPrefix(trimmed)
            guard let separatorIndex = assignment.firstIndex(of: "=") else {
                throw ParseError.malformedLine(line: lineNumber, content: String(trimmed))
            }

            let key = String(trimHorizontalWhitespace(assignment[..<separatorIndex]))
            guard isValidKey(key) else {
                throw ParseError.invalidKey(line: lineNumber, key: key)
            }

            let valueStart = assignment.index(after: separatorIndex)
            let rawValue = trimHorizontalWhitespace(assignment[valueStart...])
            let value = stripMatchingQuotes(rawValue)
            result[key] = value
        }

        return result
    }

    private static func trimHorizontalWhitespace(_ value: Substring) -> Substring {
        var start = value.startIndex
        var end = value.endIndex
        while start < end, value[start] == " " || value[start] == "\t" {
            start = value.index(after: start)
        }
        while end > start {
            let before = value.index(before: end)
            if value[before] == " " || value[before] == "\t" {
                end = before
            } else {
                break
            }
        }
        return value[start..<end]
    }

    private static func stripExportPrefix(_ line: Substring) -> Substring {
        guard line.hasPrefix("export") else { return line }
        let afterExport = line.dropFirst("export".count)
        guard let next = afterExport.first, next == " " || next == "\t" else { return line }
        return trimHorizontalWhitespace(afterExport)
    }

    private static func stripMatchingQuotes(_ value: Substring) -> String {
        guard value.count >= 2 else { return String(value) }
        if (value.first == "\"" && value.last == "\"") || (value.first == "'" && value.last == "'") {
            return String(value.dropFirst().dropLast())
        }
        return String(value)
    }

    private static func isASCIIAlpha(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z")
    }

    private static func isASCIIDigit(_ scalar: UnicodeScalar) -> Bool {
        scalar >= "0" && scalar <= "9"
    }
}
