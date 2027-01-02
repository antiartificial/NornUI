import Foundation
import Testing
@testable import NornUI

@Suite("Norn Secret Env Parser")
struct NornSecretEnvParserTests {
    @Test func parsesValidLinesCommentsExportsAndQuotes() throws {
        let input = """
        # Database credentials
        DATABASE_URL=postgres://user:pass@db.internal:5432/app?sslmode=require

          # Indented comment
        export API_KEY="sk-live-12345"
        export\tSESSION_SECRET='my secret value'
        EMPTY_QUOTED=""
        SINGLE_QUOTED_EMPTY=''
        export_flag=enabled
        BASE64_TOKEN=abc123==
        """

        let parsed = try NornSecretEnvParser.parse(input)
        #expect(parsed == [
            "DATABASE_URL": "postgres://user:pass@db.internal:5432/app?sslmode=require",
            "API_KEY": "sk-live-12345",
            "SESSION_SECRET": "my secret value",
            "EMPTY_QUOTED": "",
            "SINGLE_QUOTED_EMPTY": "",
            "export_flag": "enabled",
            "BASE64_TOKEN": "abc123==",
        ])
    }

    @Test func handlesCRLFAndDuplicateKeys() throws {
        let input = "A=first\r\nB=two=three\r\nA=second\r\n"
        let parsed = try NornSecretEnvParser.parse(input)
        #expect(parsed == ["A": "second", "B": "two=three"])
    }

    @Test func preservesUnmatchedQuotesAndEmptyCommentsOnlyInput() throws {
        #expect(try NornSecretEnvParser.parse("\n  # just a comment\n\n").isEmpty)
        let parsed = try NornSecretEnvParser.parse("RAW=\"unmatched\nSINGLE='only-start")
        #expect(parsed == ["RAW": "\"unmatched", "SINGLE": "'only-start"])
    }

    @Test(arguments: ["API_KEY", "_PRIVATE", "a1_b2_C3", "X"])
    func acceptsValidKeyNames(key: String) {
        #expect(NornSecretEnvParser.isValidKey(key))
    }

    @Test(arguments: ["", "1KEY", "BAD-KEY", "BAD.KEY", "BAD KEY", "KEY$"])
    func rejectsInvalidKeyNames(key: String) {
        #expect(!NornSecretEnvParser.isValidKey(key))
    }

    @Test func throwsInvalidKeyWithLineNumber() {
        let input = """
        GOOD_KEY=ok
        123_BAD=value
        """
        #expect(throws: NornSecretEnvParser.ParseError.invalidKey(line: 2, key: "123_BAD")) {
            try NornSecretEnvParser.parse(input)
        }

        #expect(throws: NornSecretEnvParser.ParseError.invalidKey(line: 1, key: "")) {
            try NornSecretEnvParser.parse("=value")
        }

        #expect(throws: NornSecretEnvParser.ParseError.invalidKey(line: 1, key: "FOO-BAR")) {
            try NornSecretEnvParser.parse("FOO-BAR=value")
        }
    }

    @Test func throwsMalformedLineWithLineNumber() {
        let input = """
        # comment
        VALID=1
        NOT_A_PAIR
        """
        #expect(throws: NornSecretEnvParser.ParseError.malformedLine(line: 3, content: "NOT_A_PAIR")) {
            try NornSecretEnvParser.parse(input)
        }
    }
}

@Suite("Norn Secret Status Decoding")
struct NornSecretStatusTests {
    @Test func decodesFullPayload() throws {
        let json = """
        {
          "app": "mail-mcp",
          "declared": ["DATABASE_URL", "OPENAI_API_KEY"],
          "encrypted": ["DATABASE_URL", "EXTRA_KEY"],
          "missingEncrypted": ["OPENAI_API_KEY"],
          "encryptedUndeclared": ["EXTRA_KEY"],
          "plainEnvWarnings": ["LEGACY_TOKEN"],
          "ok": false
        }
        """
        let status = try JSONDecoder().decode(NornSecretStatus.self, from: Data(json.utf8))
        #expect(status == NornSecretStatus(
            app: "mail-mcp",
            declared: ["DATABASE_URL", "OPENAI_API_KEY"],
            encrypted: ["DATABASE_URL", "EXTRA_KEY"],
            missingEncrypted: ["OPENAI_API_KEY"],
            encryptedUndeclared: ["EXTRA_KEY"],
            plainEnvWarnings: ["LEGACY_TOKEN"],
            ok: false
        ))
    }

    @Test func decodesGoNullSlicesAsEmptyArrays() throws {
        let json = """
        {
          "app": "empty-app",
          "declared": null,
          "encrypted": null,
          "missingEncrypted": null,
          "encryptedUndeclared": null,
          "plainEnvWarnings": null,
          "ok": true
        }
        """
        let status = try JSONDecoder().decode(NornSecretStatus.self, from: Data(json.utf8))
        #expect(status == NornSecretStatus(
            app: "empty-app",
            declared: [],
            encrypted: [],
            missingEncrypted: [],
            encryptedUndeclared: [],
            plainEnvWarnings: [],
            ok: true
        ))
    }

    @Test func decodesOmittedOptionalArraysAsEmptyArrays() throws {
        let json = """
        {
          "app": "minimal-app",
          "ok": true
        }
        """
        let status = try JSONDecoder().decode(NornSecretStatus.self, from: Data(json.utf8))
        #expect(status.app == "minimal-app")
        #expect(status.declared.isEmpty)
        #expect(status.encrypted.isEmpty)
        #expect(status.missingEncrypted.isEmpty)
        #expect(status.encryptedUndeclared.isEmpty)
        #expect(status.plainEnvWarnings.isEmpty)
        #expect(status.ok)
    }
}

@Suite("Norn Shell Command")
struct NornShellCommandTests {
    @Test func formatsCommandWithServerAndProcess() throws {
        let url = try #require(URL(string: "https://norn.example.com/"))
        let cmd = NornShellCommand.execCommand(appID: "mail-mcp", process: "web", serverURL: url)
        #expect(cmd == "NORN_API_URL=https://norn.example.com norn exec mail-mcp --process web")
    }

    @Test func quotesUnsafeArgumentsAndOmitsEmptyProcess() {
        let cmd = NornShellCommand.execCommand(appID: "my app", process: nil, serverURL: nil)
        #expect(cmd == "norn exec 'my app'")
        #expect(NornShellCommand.shellQuote("a'b") == "'a'\"'\"'b'")
    }
}
