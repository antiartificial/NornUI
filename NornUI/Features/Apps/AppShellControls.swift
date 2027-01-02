import AppKit
import SwiftUI

nonisolated enum NornShellCommand {
    static func execCommand(appID: String, process: String?, serverURL: URL?) -> String {
        var parts: [String] = []
        if let serverURL {
            let normalized = serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !normalized.isEmpty {
                parts.append("NORN_API_URL=\(shellQuote(normalized))")
            }
        }
        parts.append("norn")
        parts.append("exec")
        parts.append(shellQuote(appID))
        if let process = process?.trimmingCharacters(in: .whitespacesAndNewlines), !process.isEmpty {
            parts.append("--process")
            parts.append(shellQuote(process))
        }
        return parts.joined(separator: " ")
    }

    static func shellQuote(_ value: String) -> String {
        guard !value.isEmpty else { return "''" }
        let safe = value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-" || scalar == "_" || scalar == "."
                || scalar == "/" || scalar == ":"
        }
        if safe { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

struct AppShellControls: View {
    let app: NornAppStatus
    let canExec: Bool
    let serverURL: URL?

    @State private var selectedProcess: String = ""
    @State private var feedback: String?

    private var processes: [String] {
        (app.spec.processes ?? [:]).keys.sorted()
    }

    private var effectiveProcess: String? {
        if processes.contains(selectedProcess) {
            return selectedProcess
        }
        return processes.first
    }

    private var command: String {
        NornShellCommand.execCommand(
            appID: app.id,
            process: effectiveProcess,
            serverURL: serverURL
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Audited Shell", systemImage: "terminal")
                    .font(.headline)
                Spacer()
                Label(
                    canExec ? "apps:exec" : "apps:exec required",
                    systemImage: canExec ? "checkmark.shield.fill" : "lock.shield"
                )
                .font(.caption2.weight(.medium))
                .foregroundStyle(canExec ? Color.green : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background((canExec ? Color.green : Color.secondary).opacity(0.12), in: Capsule())
            }

            if processes.count > 1 {
                Picker("Process", selection: processBinding) {
                    ForEach(processes, id: \.self) { process in
                        Text(process).tag(process)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("apps.shell.process")
            } else if let process = effectiveProcess {
                HStack(spacing: 6) {
                    Text("Process").font(.caption).foregroundStyle(.secondary)
                    Text(process)
                        .font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
            }

            Text(command)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityIdentifier("apps.shell.command")

            HStack(spacing: 8) {
                Button("Copy `norn exec` Command", systemImage: "doc.on.doc") {
                    copyCommand()
                }
                .accessibilityIdentifier("apps.shell.copy")

                Button("Open in Terminal", systemImage: "terminal") {
                    openInTerminal()
                }
                .disabled(!canExec)
                .accessibilityIdentifier("apps.shell.open-terminal")
            }

            if let feedback {
                Label(feedback, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("apps.shell.feedback")
            }

            Text(
                canExec
                    ? "Sessions are authenticated and recorded in the Norn audit log."
                    : "Audited shell access requires a profile token with the apps:exec scope."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("apps.shell")
        .onChange(of: app.id, initial: true) { _, _ in
            selectedProcess = processes.first ?? ""
            feedback = nil
        }
        .onChange(of: processes) { _, next in
            if !next.contains(selectedProcess) {
                selectedProcess = next.first ?? ""
            }
        }
    }

    private var processBinding: Binding<String> {
        Binding(
            get: { effectiveProcess ?? "" },
            set: { selectedProcess = $0; feedback = nil }
        )
    }

    private func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        feedback = "Copied `norn exec` command to clipboard."
    }

    private func openInTerminal() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        guard let terminalURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            feedback = "Copied to clipboard — open Terminal and paste (⌘V) to run."
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: terminalURL, configuration: configuration) { _, error in
            Task { @MainActor in
                if error == nil {
                    feedback = "Opened Terminal — command copied to clipboard (⌘V to run)."
                } else {
                    feedback = "Copied to clipboard — open Terminal and paste (⌘V) to run."
                }
            }
        }
    }
}
