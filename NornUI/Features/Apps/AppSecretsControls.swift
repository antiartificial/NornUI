import SwiftUI

struct AppSecretsControls: View {
    let app: NornAppStatus
    let profileID: UUID?
    let isConnected: Bool
    let canManage: Bool
    let issueMutationContext: () -> NornMutationContext?
    let onLoadStatus: (String) async throws -> NornSecretStatus
    let onUpdateSecrets: (String, [String: String], NornMutationContext) async throws -> Void
    let onDeleteSecret: (String, String, NornMutationContext) async throws -> Void

    @State private var status: NornSecretStatus?
    @State private var loadedContext: NornProfileAppContext?
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var deletingKey: String?
    @State private var pendingDeleteKey: String?
    @State private var editorPresentation: EditorPresentation?

    private struct EditorPresentation: Identifiable {
        let id = UUID()
        let initialMode: AddSecretsMode
        let prefilledKey: String
        let mutationContext: NornMutationContext
    }

    private var loadContext: NornProfileAppContext {
        .init(profileID: profileID, appID: app.id, isActive: isConnected)
    }

    private var currentStatus: NornSecretStatus? {
        loadedContext == loadContext ? status : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Secrets", systemImage: "key.fill")
                    .font(.headline)
                if let currentStatus {
                    statusBadge(for: currentStatus)
                }
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                }
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(!isConnected || isLoading)
                .help("Refresh secret status")
                .accessibilityLabel("Refresh secret status")
                .accessibilityIdentifier("apps.secrets.refresh")

                Button("Add Secrets…", systemImage: "plus") {
                    openEditor(mode: .single, prefilledKey: "")
                }
                .disabled(!canManage || !isConnected)
                .accessibilityIdentifier("apps.secrets.add")
            }

            if !isConnected {
                Text("Connect to the server to inspect encrypted secrets.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let loadError {
                Label(loadError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            } else if let currentStatus {
                secretsBody(currentStatus)
            } else if !isLoading {
                Text("Secret status unavailable.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let actionError {
                Label(actionError, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            if !canManage {
                Text("Managing secrets requires a connection with api:write permission.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Secrets are write-only and encrypted at rest. Stored values are never displayed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("apps.secrets")
        .task(id: loadContext) { await reload() }
        .onChange(of: canManage) { _, allowed in
            if !allowed {
                editorPresentation = nil
                pendingDeleteKey = nil
            }
        }
        .onChange(of: loadContext) { _, _ in
            editorPresentation = nil
            pendingDeleteKey = nil
            actionError = nil
        }
        .sheet(item: $editorPresentation) { presentation in
            AddSecretsSheet(
                appName: app.spec.name,
                initialMode: presentation.initialMode,
                prefilledKey: presentation.prefilledKey,
                onSave: { values in
                    try await onUpdateSecrets(app.id, values, presentation.mutationContext)
                    await reload()
                }
            )
        }
        .alert(
            "Delete secret “\(pendingDeleteKey ?? "")”?",
            isPresented: Binding(
                get: { pendingDeleteKey != nil },
                set: { if !$0 { pendingDeleteKey = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                if let key = pendingDeleteKey {
                    pendingDeleteKey = nil
                    deleteSecret(key: key)
                }
            }
            Button("Cancel", role: .cancel) { pendingDeleteKey = nil }
        } message: {
            Text("This removes the encrypted value for \(pendingDeleteKey ?? "this key") from \(app.spec.name). Existing allocations keep their current environment until restarted or redeployed.")
        }
    }

    @ViewBuilder
    private func statusBadge(for status: NornSecretStatus) -> some View {
        if !status.missingEncrypted.isEmpty {
            Label("\(status.missingEncrypted.count) missing", systemImage: "exclamationmark.triangle.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.orange.opacity(0.14), in: Capsule())
        } else if !status.encrypted.isEmpty {
            Label("\(status.encrypted.count) encrypted", systemImage: "lock.fill")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
        }
    }

    @ViewBuilder
    private func secretsBody(_ status: NornSecretStatus) -> some View {
        let missing = status.missingEncrypted.sorted()
        let encrypted = status.encrypted.sorted()
        let undeclaredSet = Set(status.encryptedUndeclared)

        if !missing.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Missing declared secrets")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                ForEach(missing, id: \.self) { key in
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(key)
                            .font(.system(.callout, design: .monospaced))
                            .lineLimit(1)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Set") {
                            openEditor(mode: .single, prefilledKey: key)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!canManage)
                        .accessibilityIdentifier("apps.secrets.set.\(key)")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }

        if !encrypted.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if !missing.isEmpty {
                    Text("Encrypted keys")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                ForEach(encrypted, id: \.self) { key in
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(key)
                            .font(.system(.callout, design: .monospaced))
                            .lineLimit(1)
                            .textSelection(.enabled)
                        if undeclaredSet.contains(key) {
                            Text("undeclared")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                        Spacer()
                        if deletingKey == key {
                            ProgressView().controlSize(.mini)
                        } else {
                            Button("Delete \(key)", systemImage: "trash") {
                                pendingDeleteKey = key
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .disabled(!canManage || deletingKey != nil)
                            .help(canManage ? "Delete \(key)" : "Requires api:write permission")
                            .accessibilityIdentifier("apps.secrets.delete.\(key)")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        } else if missing.isEmpty {
            Text("No encrypted secrets stored for this app.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if !status.plainEnvWarnings.isEmpty {
            Label(
                "Plaintext env warnings: \(status.plainEnvWarnings.sorted().joined(separator: ", "))",
                systemImage: "exclamationmark.shield"
            )
            .font(.caption)
            .foregroundStyle(.orange)
            .textSelection(.enabled)
        }
    }

    private func openEditor(mode: AddSecretsMode, prefilledKey: String) {
        guard canManage, isConnected, let context = issueMutationContext() else { return }
        actionError = nil
        editorPresentation = EditorPresentation(
            initialMode: mode,
            prefilledKey: prefilledKey,
            mutationContext: context
        )
    }

    private func deleteSecret(key: String) {
        guard canManage, isConnected, deletingKey == nil, let context = issueMutationContext() else { return }
        deletingKey = key
        actionError = nil
        Task {
            do {
                try await onDeleteSecret(app.id, key, context)
                deletingKey = nil
                await reload()
            } catch is CancellationError {
                deletingKey = nil
            } catch {
                deletingKey = nil
                actionError = error.localizedDescription
            }
        }
    }

    private func reload() async {
        let requested = loadContext
        guard requested.isActive else {
            status = nil
            loadedContext = nil
            loadError = nil
            isLoading = false
            return
        }
        isLoading = true
        loadError = nil
        do {
            let fetched = try await onLoadStatus(requested.appID)
            guard !Task.isCancelled, loadContext == requested else { return }
            status = fetched
            loadedContext = requested
            isLoading = false
        } catch is CancellationError {
            if loadContext == requested { isLoading = false }
        } catch {
            guard !Task.isCancelled, loadContext == requested else { return }
            loadError = error.localizedDescription
            isLoading = false
        }
    }
}

private enum AddSecretsMode: String, CaseIterable, Identifiable {
    case single = "Single Secret"
    case bulkEnv = "Paste .env"
    var id: String { rawValue }
}

private struct AddSecretsSheet: View {
    let appName: String
    let onSave: ([String: String]) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: AddSecretsMode
    @State private var singleKey: String
    @State private var singleValue = ""
    @State private var envText = ""
    @State private var isSaving = false
    @State private var saveError: String?

    init(
        appName: String,
        initialMode: AddSecretsMode,
        prefilledKey: String,
        onSave: @escaping ([String: String]) async throws -> Void
    ) {
        self.appName = appName
        self.onSave = onSave
        _mode = State(initialValue: initialMode)
        _singleKey = State(initialValue: prefilledKey)
    }

    private var trimmedSingleKey: String {
        singleKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var singleKeyIsValid: Bool {
        NornSecretEnvParser.isValidKey(trimmedSingleKey)
    }

    private var parsedEnvResult: Result<[String: String], NornSecretEnvParser.ParseError> {
        do {
            let parsed = try NornSecretEnvParser.parse(envText)
            return .success(parsed)
        } catch let error as NornSecretEnvParser.ParseError {
            return .failure(error)
        } catch {
            return .failure(.malformedLine(line: 1, content: ""))
        }
    }

    private var canSave: Bool {
        guard !isSaving else { return false }
        switch mode {
        case .single:
            return singleKeyIsValid && !singleValue.isEmpty
        case .bulkEnv:
            if case let .success(values) = parsedEnvResult {
                return !values.isEmpty
            }
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Secrets to \(appName)")
                .font(.headline)

            Picker("Mode", selection: $mode) {
                ForEach(AddSecretsMode.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("apps.secrets.sheet.mode")

            switch mode {
            case .single:
                singleSecretFields
            case .bulkEnv:
                bulkEnvFields
            }

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Spacer()
                if isSaving {
                    ProgressView().controlSize(.small)
                }
                Button("Save Secrets") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                    .accessibilityIdentifier("apps.secrets.sheet.save")
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var singleSecretFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Key").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                TextField("OPENAI_API_KEY", text: $singleKey)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityIdentifier("apps.secrets.sheet.key")
                if !trimmedSingleKey.isEmpty && !singleKeyIsValid {
                    Text("Use letters, digits, and underscores starting with a letter or underscore.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Value").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                SecureField("Secret value", text: $singleValue)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("apps.secrets.sheet.value")
            }

            Text("Values are encrypted on the Norn server and cannot be read back.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var bulkEnvFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paste KEY=VALUE lines. Blank lines, # comments, and export prefixes are supported.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $envText)
                .font(.system(.body, design: .monospaced))
                .frame(height: 170)
                .padding(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(.quaternary, lineWidth: 1)
                )
                .accessibilityIdentifier("apps.secrets.sheet.env")

            switch parsedEnvResult {
            case let .success(values):
                if values.isEmpty {
                    Text("0 keys parsed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label(
                        "\(values.count) key\(values.count == 1 ? "" : "s") ready to encrypt",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.green)
                }
            case let .failure(error):
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func save() {
        let payload: [String: String]
        switch mode {
        case .single:
            guard singleKeyIsValid, !singleValue.isEmpty else { return }
            payload = [trimmedSingleKey: singleValue]
        case .bulkEnv:
            guard case let .success(values) = parsedEnvResult, !values.isEmpty else { return }
            payload = values
        }

        isSaving = true
        saveError = nil
        Task {
            do {
                try await onSave(payload)
                dismiss()
            } catch {
                isSaving = false
                saveError = error.localizedDescription
            }
        }
    }
}
