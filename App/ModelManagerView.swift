import SwiftUI
import UniformTypeIdentifiers

/// The Models workspace. One scrolling list of informative rows: local catalog models
/// first, then remote (BYOK) providers. Each row surfaces the model's
/// identity, fit verdict and specs at a glance, with exactly one prominent
/// action and everything destructive tucked into an overflow menu.
struct ModelManagerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    /// Models is normally rendered as a Settings destination.  The standalone
    /// variant remains available for older callers, but no longer determines
    /// the sheet size or navigation flow.
    let embedded: Bool
    /// True while an import validation/copy runs off-main — multi-GB copies
    /// must never block the UI.
    @State private var importInProgress = false
    @State private var searchText = ""
    /// What you already have comes first. Opening on Discover put a download
    /// catalogue in front of someone whose models are already on the machine —
    /// the page's job is "what runs my next message", and that answer lives in
    /// Downloaded and Connected, not in a store.
    @State private var libraryFilter = "Downloaded"
    private let device = DeviceProfile.current()

    init(embedded: Bool = false) {
        self.embedded = embedded
    }

    var body: some View {
        VStack(spacing: 0) {
            if !embedded {
                ManagerHeaderView(
                    device: device,
                    recommendedName: CatalogLibrary.recommendedChat(device: device)?.displayName,
                    freeBytes: appState.availableBudget,
                    totalBytes: MemoryAdvisor.physicalMemory,
                    importing: importInProgress,
                    onImport: importModel,
                    onDone: { dismiss() })
            }

            ModelManagerLibraryBar(
                searchText: $searchText,
                localCount: CatalogLibrary.sections(
                    device: device,
                    keepIDs: Set(appState.modelStore.installed.map(\.id))
                ).reduce(0) { $0 + $1.models.count },
                device: device,
                freeBytes: appState.availableBudget,
                totalBytes: MemoryAdvisor.physicalMemory,
                recommendedName: CatalogLibrary.recommendedChat(device: device)?.displayName,
                importing: importInProgress,
                showsImport: embedded,
                embedded: embedded,
                onImport: importModel
            )

            // Library section switch. Order follows what you already have;
            // each segment stays individually reachable from UI tests.
            CompanionSegments(selection: $libraryFilter, segments: [
                CompanionSegment(title: "Downloaded", value: "Downloaded"),
                CompanionSegment(title: "Connected", value: "Connected models"),
                CompanionSegment(title: "Discover", value: "Discover"),
            ])
                .padding(.vertical, 12)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Model library filter")

            if libraryFilter == "Connected models" {
                if embedded {
                    CompanionConnectedModelsView(query: searchText)
                } else {
                    ModelPickerPopover()
                        .frame(height: 520)
                }
            } else if embedded {
                LocalModelsSection(query: searchText, installedOnly: libraryFilter == "Downloaded",
                                   importing: importInProgress,
                                   onDiscover: { searchText = ""; libraryFilter = "Discover" },
                                   onImport: importModel,
                                   onClearSearch: { searchText = "" })
            } else {
                ScrollView {
                    LocalModelsSection(query: searchText, installedOnly: libraryFilter == "Downloaded")
                        .vampPageColumn()
                }
            }
        }

        // Embedded in Settings the window root already owns the single
        // continuous atmosphere; only the standalone variant needs its own.
        .background { if !embedded { Theme.workspaceCanvas } }
        .frame(maxWidth: .infinity)
        .tint(Theme.accent)
        // Re-sync with reality every open: models imported/copied/deleted
        // outside the registry (or left unregistered by an interrupted
        // import) must not show stale Download/Load states.
        .onAppear { appState.modelStore.rescanFromDisk() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appState.modelStore.rescanFromDisk()
        }
    }

    /// Native Companion connected-models list for the embedded Models tab.
    /// Replaces embedding `ModelPickerPopover` (which nested scroll views and
    /// called `@Environment(\.dismiss)`, closing the main Companion window).
    private struct CompanionConnectedModelsView: View {
        @EnvironmentObject private var appState: AppState
        let query: String

        private var trimmedQuery: String {
            query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        private var codexModels: [CodexModelProfile] {
            guard !CompanionDistribution.isAppStore,
                  appState.codexAccount.isSignedIn else { return [] }
            let all = appState.codexAccount.models
            guard !trimmedQuery.isEmpty else { return all }
            return all.filter {
                $0.displayName.lowercased().contains(trimmedQuery)
                    || $0.id.lowercased().contains(trimmedQuery)
                    || "chatgpt".contains(trimmedQuery)
                    || "openai".contains(trimmedQuery)
            }
        }

        private var remoteEndpoints: [RemoteEndpoint] {
            let prefs = AppPreferencesStore.shared.current
            var endpoints: [RemoteEndpoint] = []
            for profile in prefs.remoteModelProfiles.values {
                if profile.provider == .custom {
                    let hasKey = profile.providerKey.map { APIKeyStore.shared.hasKey(forProviderID: $0) }
                        ?? APIKeyStore.shared.hasKey(for: .custom)
                    let base = profile.baseURL ?? prefs.customBaseURL
                    guard hasKey || (base != nil && !(base ?? "").isEmpty) else { continue }
                } else {
                    guard APIKeyStore.shared.hasKey(for: profile.provider) else { continue }
                }
                let ep = RemoteEndpoint(
                    provider: profile.provider,
                    model: profile.model,
                    providerID: profile.providerKey,
                    displayName: profile.providerDisplayName,
                    baseURL: profile.baseURL.flatMap(URL.init(string:)),
                    apiProtocol: profile.apiProtocol)
                endpoints.append(ep)
            }
            let sorted = endpoints.sorted {
                if $0.effectiveDisplayName != $1.effectiveDisplayName {
                    return $0.effectiveDisplayName.localizedCaseInsensitiveCompare($1.effectiveDisplayName) == .orderedAscending
                }
                return $0.model.localizedCaseInsensitiveCompare($1.model) == .orderedAscending
            }
            guard !trimmedQuery.isEmpty else { return sorted }
            return sorted.filter {
                $0.model.lowercased().contains(trimmedQuery)
                    || $0.effectiveDisplayName.lowercased().contains(trimmedQuery)
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Connected providers")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CompanionBrand.secondary)
                    Spacer()
                    Button("Manage Providers…") {
                        NotificationCenter.default.post(name: .openProviderSettings, object: nil)
                    }
                    .buttonStyle(CompanionArcadeButtonStyle())
                }

                if codexModels.isEmpty && remoteEndpoints.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(trimmedQuery.isEmpty ? "No connected providers yet" : "No connected models match \"\(query)\"")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(CompanionBrand.ink)
                        Text(trimmedQuery.isEmpty
                             ? "Connect OpenAI, Anthropic, Google Gemini, OpenRouter, or a custom endpoint to use cloud models from Vamp Assistant on iPhone and iPad."
                             : "Try a different search term or add a model in Manage Providers.")
                            .font(.system(size: 13))
                            .foregroundStyle(CompanionBrand.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if trimmedQuery.isEmpty {
                            Button("Connect a Provider…") {
                                NotificationCenter.default.post(name: .openProviderSettings, object: nil)
                            }
                            .buttonStyle(CompanionArcadeButtonStyle(primary: true))
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .companionCard()
                } else {
                    if !codexModels.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("ChatGPT Account")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(CompanionBrand.secondary)
                            VStack(spacing: 6) {
                                ForEach(codexModels) { model in
                                    let isActive = appState.activeModelID == "codex:\(model.id)"
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(model.displayName)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(CompanionBrand.ink)
                                            Text(model.id)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(CompanionBrand.tertiary)
                                        }
                                        Spacer()
                                        if isActive {
                                            Label("Active", systemImage: "checkmark.circle.fill")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(CompanionBrand.green)
                                        } else {
                                            Button("Use") {
                                                Task { _ = await appState.activateCodex(model: model) }
                                            }
                                            .buttonStyle(CompanionArcadeButtonStyle())
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .companionCard()
                                }
                            }
                        }
                    }

                    if !remoteEndpoints.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("API Providers")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(CompanionBrand.secondary)
                            VStack(spacing: 6) {
                                ForEach(Array(remoteEndpoints.enumerated()), id: \.offset) { _, endpoint in
                                    let isActive = appState.activeModelID == endpoint.model
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(endpoint.model)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(CompanionBrand.ink)
                                                .lineLimit(1)
                                            Text(endpoint.effectiveDisplayName)
                                                .font(.caption)
                                                .foregroundStyle(CompanionBrand.secondary)
                                        }
                                        Spacer()
                                        if isActive {
                                            Label("Active", systemImage: "checkmark.circle.fill")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(CompanionBrand.green)
                                        } else {
                                            Button("Use") {
                                                Task { _ = await appState.activateRemote(endpoint: endpoint) }
                                            }
                                            .buttonStyle(CompanionArcadeButtonStyle())
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .companionCard()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Search and catalog metadata sit in their own stable row so the header
    /// stays focused on hardware budget and import actions.
    private struct ModelManagerLibraryBar: View {
        @Binding var searchText: String
        let localCount: Int
        let device: DeviceProfile
        let freeBytes: UInt64
        let totalBytes: UInt64
        let recommendedName: String?
        let importing: Bool
        let showsImport: Bool
        var embedded: Bool = false
        let onImport: () -> Void

        private var usedFraction: Double {
            guard totalBytes > 0 else { return 0 }
            return min(1, max(0, 1 - Double(freeBytes) / Double(totalBytes)))
        }

        var body: some View {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(alignment: .center, spacing: Spacing.md) {
                    VampSearchField(placeholder: "Filter models", text: $searchText)
                        .frame(maxWidth: .infinity)

                    Spacer(minLength: Spacing.md)

                    if showsImport {
                        if importing {
                            ProgressView()
                                .controlSize(.small)
                                .help("Importing model…")
                        } else {
                            Button("Import…", systemImage: "square.and.arrow.down", action: onImport)
                                .buttonStyle(CompanionArcadeButtonStyle())
                                .controlSize(.large)
                                .help("Import a local MLX, GGUF, or Apple Core AI model pack")
                        }
                    }
                }

                HStack {
                    Label(device.summary, systemImage: "desktopcomputer")
                    Spacer()
                    Label("\(ByteFormatter.bytes(freeBytes)) available", systemImage: "memorychip")
                        .foregroundStyle(Theme.positive)
                }
                .font(.system(size: 12))
                .foregroundStyle(CompanionBrand.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .companionCard()
        }

    }

    /// Pick a local model — MLX, GGUF, or an Apple Core AI resource pack — and
    /// register it as a user-catalog model.
    private func importModel() {
        let panel = NSOpenPanel()
        panel.title = "Import local model"
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = CompanionDistribution.isAppStore ? [.folder] : [.folder, UTType(filenameExtension: "gguf") ?? .data]
        panel.message = CompanionDistribution.isAppStore ? "Select an MLX model folder containing config.json and safetensors weights." : "Select an MLX folder, a .gguf model, or a Core AI pack (metadata.json + .aimodel)."
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let scoped = url.startAccessingSecurityScopedResource()
        if CompanionDistribution.isAppStore {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            guard names.contains("config.json"), names.contains(where: { $0.hasSuffix(".safetensors") }) else {
                if scoped { url.stopAccessingSecurityScopedResource() }
                presentImportError("Choose an MLX model folder. Other formats are supported by the website edition.")
                return
            }
        }
        let base = appState.modelStore.modelsBaseURL
        importInProgress = true
        Task {
            defer {
                importInProgress = false
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                // Validation and the (possibly multi-GB) copy run off-main.
                let catalog = try await Task.detached(priority: .userInitiated) {
                    try Self.prepareImport(from: url, modelsBase: base)
                }.value
                var userModels = ModelCatalog.loadUserModels()
                userModels.removeAll { $0.id == catalog.id }
                userModels.append(catalog)
                ModelCatalog.saveUserModels(userModels)
                _ = appState.modelStore.register(catalogModel: catalog, sizeBytes: catalog.diskBytes)
                appState.modelStore.objectWillChange.send()
            } catch {
                presentImportError(error.localizedDescription)
            }
        }
    }

    private enum ImportError: Error, LocalizedError {
        case notAModel
        case missingConfig
        case missingWeights
        case incompleteDownloads
        case copyFailed(String)

        var errorDescription: String? {
            switch self {
            case .notAModel:
                "Choose an MLX model folder, a .gguf model, or a Core AI pack."
            case .missingConfig:
                "No config.json found in the selected folder."
            case .missingWeights:
                "No MLX, GGUF, or Core AI model resources were found in the selected folder."
            case .incompleteDownloads:
                "The folder contains incomplete downloads (.incomplete files). Finish the download first."
            case .copyFailed(let detail):
                "Copy failed: \(detail)"
            }
        }
    }

    /// Validates the selection, copies it into the managed Models directory
    /// (unless already there) and returns the catalog entry. Called off-main.
    nonisolated private static func prepareImport(from url: URL, modelsBase: URL) throws -> CatalogModel {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw ImportError.notAModel
        }

        // Single .gguf file: wrap it in a managed folder named after the file.
        if !isDirectory.boolValue {
            guard url.pathExtension.lowercased() == "gguf" else { throw ImportError.notAModel }
            let stem = url.deletingPathExtension().lastPathComponent
            let destDir = modelsBase.appendingPathComponent(stem, isDirectory: true)
            let destFile = destDir.appendingPathComponent(url.lastPathComponent)
            if !fm.fileExists(atPath: destFile.path) {
                do {
                    try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                    try fm.copyItem(at: url, to: destFile)
                } catch {
                    throw ImportError.copyFailed(error.localizedDescription)
                }
            }
            let size = fileSize(at: destFile)
            // Sniff the copied file's GGUF header for the real architecture
            // and training context length; the fallbacks match llama-server's
            // --ctx-size default so utilization % stays honest when the
            // header can't be read.
            let sniffed = GGUFMetadata.read(from: destFile)
            return CatalogModel(
                id: stem,
                repo: url.path,
                displayName: prettifiedName(stem),
                family: sniffed?.architecture?.capitalized ?? "GGUF",
                parameters: "—",
                quantization: ggufQuantization(stem) ?? "GGUF",
                diskBytes: size,
                contextWindow: sniffed?.contextLength ?? 8_192,
                minRAMGB: max(6, Int(Double(size) / 1_000_000_000 * 1.5)),
                recommendedRAMGB: max(8, Int(Double(size) / 1_000_000_000 * 2)),
                notes: "Imported from \(url.path)",
                format: .gguf,
                kind: CatalogModel.Kind.inferred(
                    family: sniffed?.architecture?.capitalized ?? "GGUF",
                    role: .chat,
                    id: stem),
                lanes: [])
        }

        if QwenStreamArtifact.recognizesConfiguration(url) {
            _ = try QwenStreamArtifact.inspect(url)
            try QwenStreamArtifact.verifyPayloads(url)
            var model = ModelCatalog.bundled.first { $0.id == QwenStreamArtifact.modelID }!
            // Keep external models in place. The bookmark is private user
            // state; uninstall forgets this registration without deleting files.
            model.directoryBookmark = try url.bookmarkData(options: .withSecurityScope,
                includingResourceValuesForKeys: nil, relativeTo: nil)
            return model
        }

        // Folder import: MLX, GGUF, or a recursively nested Core AI pack.
        let contents = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
        if contents.contains(where: { $0.hasSuffix(".incomplete") }) {
            throw ImportError.incompleteDownloads
        }
        let hasSafetensors = contents.contains { $0.hasSuffix(".safetensors") }
        let hasGGUF = contents.contains { $0.lowercased().hasSuffix(".gguf") }
        let hasCoreAI = ModelStore.isCompleteCoreAIPack(at: url)
        let format: CatalogModel.Format
        if hasCoreAI {
            format = .coreAI
        } else if hasSafetensors {
            guard fm.fileExists(atPath: url.appendingPathComponent("config.json").path) else {
                throw ImportError.missingConfig
            }
            format = .mlx
        } else if hasGGUF {
            format = .gguf
        } else {
            throw ImportError.missingWeights
        }

        // Read model config for display metadata when present (GGUF folders
        // usually ship no config.json). MLXModelInspector also understands
        // nested Qwen3.5 text/vision configs and their quantization metadata.
        var family = format == .gguf ? "GGUF" : (format == .coreAI ? "Core AI" : "Custom")
        var contextWindow = format == .gguf || format == .coreAI ? 8_192 : 32_768
        var parameters = "—"
        var quantization = format == .gguf
            ? (ggufQuantization(url.lastPathComponent) ?? "GGUF")
            : (format == .coreAI ? "Core AI" : "—")
        var mlxMetadata: MLXModelInspector.Metadata?
        if format == .mlx, let metadata = MLXModelInspector.read(from: url) {
            mlxMetadata = metadata
            family = metadata.family
            contextWindow = metadata.contextWindow
            parameters = metadata.parameters
            quantization = metadata.quantization
        }

        // GGUF folders: the header inside the .gguf is the source of truth —
        // it wins over any config.json the folder happens to carry.
        if format == .gguf,
           let ggufName = contents.first(where: { $0.lowercased().hasSuffix(".gguf") }),
           let sniffed = GGUFMetadata.read(from: url.appendingPathComponent(ggufName)) {
            if let contextLength = sniffed.contextLength { contextWindow = contextLength }
            if let architecture = sniffed.architecture { family = architecture.capitalized }
        }

        let dirName = MLXModelInspector.suggestedID(for: url)
        let size = (try? ModelStore.sizeOfDirectory(url)) ?? 0
        let displayName = mlxMetadata.map {
            MLXModelInspector.displayName(for: url, metadata: $0)
        } ?? prettifiedName(dirName)

        // Copy into the managed Models directory if it isn't already there.
        let dest = modelsBase.appendingPathComponent(dirName, isDirectory: true)
        if !fm.fileExists(atPath: dest.path) {
            do {
                try fm.copyItem(at: url, to: dest)
            } catch {
                throw ImportError.copyFailed(error.localizedDescription)
            }
        }

        return CatalogModel(
            id: dirName,
            repo: url.path,
            displayName: displayName,
            family: family,
            parameters: parameters,
            quantization: quantization,
            diskBytes: size,
            contextWindow: contextWindow,
            minRAMGB: max(6, Int(Double(size) / 1_000_000_000 * 1.5)),
            recommendedRAMGB: max(8, Int(Double(size) / 1_000_000_000 * 2)),
            notes: format == .coreAI
                ? "Imported Apple Core AI pack from \(url.path). Not runnable yet — use MLX or GGUF."
                : mlxMetadata?.isVisionLanguage == true
                ? "Imported multimodal MLX model (text + vision weights) from \(url.path)"
                : "Imported from \(url.path)",
            format: format,
            kind: mlxMetadata?.isVisionLanguage == true
                ? .vision
                : CatalogModel.Kind.inferred(family: family, role: .chat, id: dirName),
            lanes: [])
    }

    /// "qwen3-4b-4bit" → "Qwen3 4b 4bit".
    nonisolated private static func prettifiedName(_ name: String) -> String {
        name.replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Extracts a quantization label from a GGUF name
    /// ("…-Q4_K_M.gguf" → "Q4_K_M").
    nonisolated private static func ggufQuantization(_ stem: String) -> String? {
        let pattern = #"(?i)[\-_.](PQ\d(?:_\d)?|PTQ\d(?:_\d)?|Q\d(?:_K)?(?:_[SMXL])?|IQ\d(?:_[A-Z\d]+)?|F(?:16|32|8_0)|BF16)(?=[\-_.]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: stem)
        else { return nil }
        return String(stem[range]).uppercased()
    }

    nonisolated private static func fileSize(at url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func presentImportError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Import failed"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }
}

// MARK: - Header

/// Title row + a live RAM-budget gauge, so the user sees headroom at a
/// glance instead of parsing a caption.
private struct ManagerHeaderView: View {
    let device: DeviceProfile
    let recommendedName: String?
    let freeBytes: UInt64
    let totalBytes: UInt64
    var importing: Bool = false
    let onImport: () -> Void
    let onDone: () -> Void

    private var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, 1 - Double(freeBytes) / Double(totalBytes)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text("Models")
                    .font(.app(size: 17, weight: .semibold ))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if importing {
                    ProgressView()
                        .controlSize(.small)
                        .help("Importing model…")
                } else {
                    Button("Import…", action: onImport)
                        .buttonStyle(LFCapsuleButtonStyle(height: 34))
                        .help("Import a local MLX, GGUF, or Apple Core AI model pack")
                }
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(LFCapsuleButtonStyle(tone: .primary, height: 34))
            }

            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Label(device.summary, systemImage: "cpu")
                        .font(.app(size: 11.5, weight: .medium ))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text(device.catalogCaption)
                        .font(.app(size: 11.5 ))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                if let recommendedName {
                    Text("Daily pick: \(recommendedName)")
                        .font(.app(size: 11.5 ))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                HStack {
                    Label("RAM budget", systemImage: "memorychip")
                        .font(.app(size: 11.5, weight: .medium ))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text("\(ByteFormatter.bytes(freeBytes)) free of \(ByteFormatter.bytes(totalBytes))")
                        .font(.app(size: 11.5 ))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textTertiary)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.surfaceInset)
                        Capsule()
                            .fill(Theme.accentGradient)
                            .frame(width: max(4, proxy.size.width * usedFraction))
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(.horizontal, Chrome.pageHPadding)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.hairline).frame(height: 0.75)
        }
    }
}

// MARK: - Local models

private struct LocalModelsSection: View {
    @EnvironmentObject private var appState: AppState
    let query: String
    var installedOnly = false
    var importing = false
    var onDiscover: (() -> Void)?
    var onImport: (() -> Void)?
    var onClearSearch: (() -> Void)?
    private let device = DeviceProfile.current()

    var body: some View {
        let keepIDs = Set(appState.modelStore.installed.map(\.id))
        let recommended = CatalogLibrary.recommendedIDs(device: device)
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sections = CatalogLibrary.sections(device: device, keepIDs: keepIDs).compactMap { section -> CatalogLibrary.Section? in
            let models = normalizedQuery.isEmpty
                ? section.models
                : section.models.filter {
                    $0.displayName.lowercased().contains(normalizedQuery)
                        || $0.family.lowercased().contains(normalizedQuery)
                        || $0.format.rawValue.lowercased().contains(normalizedQuery)
                }
            let visible = models.filter { !installedOnly || keepIDs.contains($0.id) }
            guard !visible.isEmpty else { return nil }
            return CatalogLibrary.Section(id: section.id, models: visible)
        }
        LazyVStack(alignment: .leading, spacing: Spacing.lg) {
            if sections.isEmpty {
                CompanionModelEmptyState(isDownloaded: installedOnly && normalizedQuery.isEmpty,
                                         importing: importing,
                                         onDiscover: onDiscover, onImport: onImport,
                                         onClearSearch: normalizedQuery.isEmpty ? nil : onClearSearch)
            } else {
                ForEach(sections) { section in
                    LazyVStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: section.title, systemImage: section.systemImage)
                        LazyVStack(spacing: 0) {
                            ForEach(section.models) { model in
                                CompanionModelRow(model: model, isRecommended: recommended.contains(model.id))
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: CompanionBrand.radius, style: .continuous))
                        .companionCard()
                        .accessibilityIdentifier("companion-model-list")
                    }
                }
            }
        }
    }
}

private struct CompanionModelEmptyState: View {
    let isDownloaded: Bool
    let importing: Bool
    let onDiscover: (() -> Void)?
    let onImport: (() -> Void)?
    let onClearSearch: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: isDownloaded ? "square.stack.3d.up" : "magnifyingglass")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(CompanionBrand.accentInk)
                .frame(width: 50, height: 50)
                .background(CompanionBrand.accent.opacity(0.1), in: Circle())
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(isDownloaded ? "No downloaded models" : "No matching models")
                    .font(.system(size: 20, weight: .semibold))
                    .accessibilityIdentifier("companion-empty-library")
                Text(isDownloaded
                     ? "Download your first model or import one you already have."
                     : "Try another name or model family.")
                    .font(.system(size: 14)).foregroundStyle(CompanionBrand.secondary)
                    .frame(maxWidth: 390)
            }
            HStack(spacing: 10) {
                if isDownloaded, let onDiscover {
                    Button("Discover models", action: onDiscover).buttonStyle(CompanionArcadeButtonStyle(primary: true))
                        .accessibilityIdentifier("companion-discover-models")
                }
                if isDownloaded, let onImport {
                    Button("Import…", action: onImport).buttonStyle(CompanionArcadeButtonStyle()).disabled(importing)
                }
                if let onClearSearch {
                    Button("Clear search", action: onClearSearch).buttonStyle(CompanionArcadeButtonStyle())
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 215, alignment: .center)
        .companionCard()
    }
}

private struct ModelManagerEmptySearch: View {
    let query: String

    var body: some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            VStack(alignment: .leading, spacing: 3) {
                Text("No models found")
                    .font(.app(size: 13, weight: .semibold ))
                    .foregroundStyle(Theme.textPrimary)
                Text("Try a different search than \"\(query)\".")
                    .font(.app(size: 11.5 ))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .vampOutlineCard()
    }
}

/// Sentence-case section label with a glyph.
private struct SectionHeader: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(CompanionBrand.secondary)
        .padding(.horizontal, 4)
    }
}

// MARK: - Model row

private struct CompanionModelRow: View {
    @EnvironmentObject private var appState: AppState
    let model: CatalogModel
    var isRecommended: Bool = false
    @State private var showDetails = false

    private var downloadState: ModelDownloadManager.State {
        appState.downloadManager.state(for: model.id)
    }

    private var budget: MemoryAdvisor.Budget { appState.budget(for: model) }

    private var isActive: Bool { appState.activeModelID == model.id }

    private var capabilityLabel: String {
        if model.role == .vision { return "Vision sidecar" }
        return model.kind == .coding ? "Coding" : "General chat"
    }

    private var modelSummary: String {
        let installed = appState.modelStore.installedModel(id: model.id)
        if installed?.isSharedFromAssistant == true {
            return "Shared with Vamp Assistant. Uses the existing model files."
        }
        guard model.notes.hasPrefix("Imported from ") else { return model.notes }
        return installed?.basePath != nil || installed?.directoryBookmark != nil
            ? "Linked local model. Files stay in their original folder."
            : "Imported model in your Companion library."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                ModelGlyph(format: model.format, isActive: isActive)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text(model.displayName)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(CompanionBrand.ink).lineLimit(2)
                        if isActive {
                            Text("Loaded").font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.positive)
                        }
                    }
                    HStack(spacing: 9) {
                        Text(model.format.rawValue.uppercased())
                            .font(.system(size: 11, weight: .semibold))
                        Text(capabilityLabel).font(.system(size: 12))
                    }.foregroundStyle(CompanionBrand.secondary)
                    sizeChips
                    Text(modelSummary).font(.system(size: 13))
                        .foregroundStyle(CompanionBrand.secondary).lineLimit(2).lineSpacing(2)
                    if isRecommended {
                        Label("Recommended for this Mac", systemImage: "sparkles")
                            .font(.system(size: 12)).foregroundStyle(CompanionBrand.secondary)
                    }
                    DownloadStatusView(state: downloadState)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 14) {
                    VerdictBadge(verdict: isActive ? .fits : budget.verdict,
                                 projectedFootprint: budget.projectedFootprint)
                    Text("\(ByteFormatter.bytes(budget.projectedFootprint)) peak")
                        .font(.system(size: 12)).foregroundStyle(CompanionBrand.secondary)
                        .help("Estimated peak memory needed to run this model")
                    ModelActions(model: model, isActive: isActive,
                                 downloadState: downloadState, budget: budget)
                    Button(showDetails ? "Hide details" : "Details") { showDetails.toggle() }
                        .buttonStyle(.borderless).font(.system(size: 12))
                        .foregroundStyle(CompanionBrand.secondary)
                }
                .frame(width: 150, alignment: .trailing)
            }
            if showDetails {
                specReadout.padding(.leading, 46)
                if !isActive, case .wontFit(let reason) = budget.verdict {
                    Text(reason).font(.system(size: 13)).foregroundStyle(Theme.danger)
                        .padding(.leading, 46)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isActive ? CompanionBrand.accent.opacity(0.06) : Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle().fill(CompanionBrand.stroke.opacity(0.5)).frame(height: 0.75)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion-model-row-\(model.id)")
    }

    /// Parameters, precision and size as scannable chips rather than one run-on
    /// sentence. Installed rows use the measured on-disk size; the catalog
    /// estimate (~) only labels models that are not here yet.
    private var sizeChips: some View {
        HStack(spacing: 6) {
            SpecChip(text: model.parameters)
            SpecChip(text: model.quantization)
            if let installed = appState.modelStore.installedModel(id: model.id),
               appState.modelStore.isInstalled(catalogModel: model) {
                SpecChip(text: ByteFormatter.bytes(installed.sizeBytes))
            } else {
                // Catalog size is an estimate, so it is labelled as one.
                SpecChip(text: "~" + ByteFormatter.bytes(model.diskBytes))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model.parameters), \(model.quantization), \(model.subtitle)")
    }

    private var specReadout: some View {
        HStack(spacing: 12) {
            technicalValue("Context", "\(model.contextWindow / 1024)K")
            technicalValue("Minimum", "\(model.minRAMGB) GB")
            technicalValue("Recommended", "\(model.recommendedRAMGB) GB")
        }
    }

    private func technicalValue(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(CompanionBrand.secondary)
            Text(value)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(CompanionBrand.ink)
        }
    }
}

/// Leading format glyph for a model row.
private struct ModelGlyph: View {
    let format: CatalogModel.Format
    let isActive: Bool
    var body: some View {
        Image(systemName: format == .gguf ? "shippingbox" : (format == .coreAI ? "apple.intelligence" : "cpu"))
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(isActive ? CompanionBrand.ink : CompanionBrand.secondary)
            .frame(width: 32, height: 32)
            .background(isActive ? CompanionBrand.accent.opacity(0.12) : CompanionBrand.inset, in: Circle())
    }
}

/// Tiny capsule for one spec (context window, RAM floors). Kept as an alias
/// so older call sites keep compiling; VampTag is the shared implementation.
private struct SpecChip: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(CompanionBrand.secondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(CompanionBrand.inset, in: Capsule())
    }
}

/// Fit verdict as a quiet tag so it scans like a status light without
/// introducing a tinted capsule family of its own.
private struct VerdictBadge: View {
    let verdict: MemoryAdvisor.Verdict
    let projectedFootprint: UInt64

    var body: some View {
        let (label, symbol): (String, String) = {
            switch verdict {
            case .fits:     return ("Fits", "checkmark.circle")
            case .marginal: return ("Marginal", "exclamationmark.circle")
            case .wontFit:  return ("Won't fit", "xmark.circle")
            }
        }()
        return HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11))
                .foregroundStyle(CompanionBrand.secondary)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CompanionBrand.secondary)
        }
            .help("Projected peak: \(ByteFormatter.bytes(projectedFootprint))")
    }
}

/// Download lifecycle status under the card text — preparing spinner,
/// progress bar, paused note or failure message.
private struct DownloadStatusView: View {
    let state: ModelDownloadManager.State

    var body: some View {
        switch state {
        case .preparing:
            HStack(spacing: Spacing.sm) {
                ProgressView().controlSize(.small)
                Text("Contacting Hugging Face…")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 2) {
                ProgressView(value: progress.fraction)
                    .tint(Theme.accent)
                    .frame(maxWidth: 320)
                Text("\(ByteFormatter.bytes(progress.completedBytes)) of \(ByteFormatter.bytes(progress.totalBytes)) — \(progress.currentFile)")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        case .paused(let progress):
            VStack(alignment: .leading, spacing: 2) {
                ProgressView(value: progress.fraction)
                    .tint(Theme.warning)
                    .frame(maxWidth: 320)
                Text("Paused at \(ByteFormatter.bytes(progress.completedBytes)) — resumes from here")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Theme.danger)
                .lineLimit(2)
        default:
            EmptyView()
        }
    }
}

// MARK: - Card actions

/// Exactly one prominent action plus an overflow menu for destructive or
/// secondary commands, so the card never shows a jagged stack of buttons.
private struct ModelActions: View {
    @EnvironmentObject private var appState: AppState
    let model: CatalogModel
    let isActive: Bool
    let downloadState: ModelDownloadManager.State
    let budget: MemoryAdvisor.Budget

    private var isInstalled: Bool {
        appState.modelStore.isInstalled(catalogModel: model)
    }

    var body: some View {
        HStack(spacing: Spacing.xs) {
            primaryAction
            overflowMenu
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .font(.appUI(size: 12.5, weight: .medium))
    }

    @ViewBuilder
    private var primaryAction: some View {
        if isInstalled {
            if model.role == .vision {
                // Vision sidecars are never loaded by hand — the app runs
                // them automatically when an image needs describing.
                InstrumentSignal(label: "Auto vision", on: true)
                    .help("Downloaded. Vamp Assistant uses this model automatically to describe image attachments and screenshots.")
            } else if isActive {
                Button("Unload") {
                    Task { await appState.deactivate() }
                }
                .buttonStyle(CompanionArcadeButtonStyle())
            } else {
                Button("Load") {
                    Task { await appState.activate(model: model) }
                }
                .buttonStyle(CompanionArcadeButtonStyle())
                .disabled(budget.verdict.fitsLoad == false)
            }
        } else if appState.modelStore.isSharedModelAvailable(id: model.id) {
            Button("Use shared model") {
                appState.modelStore.restoreSharedModel(id: model.id)
            }
            .buttonStyle(CompanionArcadeButtonStyle())
        } else {
            switch downloadState {
            case .preparing, .downloading:
                Button("Pause") {
                    appState.pauseDownload(of: model)
                }
                .buttonStyle(CompanionArcadeButtonStyle())
            case .paused:
                Button("Resume") {
                    appState.startDownload(of: model)
                }
                .buttonStyle(CompanionArcadeButtonStyle())
            case .failed:
                Button("Retry") {
                    appState.startDownload(of: model)
                }
                .buttonStyle(CompanionArcadeButtonStyle())
            case .completed:
                ProgressView().controlSize(.small)
            case .idle:
                // RAM gates LOADING, not downloading: the user may be
                // storing the model for later or for another machine.
                Button("Download") {
                    appState.startDownload(of: model)
                }
                .buttonStyle(CompanionArcadeButtonStyle())
                .help("Resumable download with integrity checks")
            }
        }
    }

    @ViewBuilder
    private var overflowMenu: some View {
        if isInstalled {
            Menu {
                Button(appState.modelStore.installedModel(id: model.id)?.isSharedFromAssistant == true
                    ? "Hide from Companion…" : "Remove…", role: .destructive, action: removeInstalled)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.app(size: 13, weight: .semibold ))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More actions")
            .accessibilityLabel("More actions for \(model.displayName)")
        } else {
            switch downloadState {
            case .preparing, .downloading, .paused:
                Menu {
                    Button("Cancel Download", role: .destructive) {
                        appState.cancelDownload(of: model)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.app(size: 13, weight: .semibold ))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More actions")
                .accessibilityLabel("Download actions for \(model.displayName)")
            default:
                EmptyView()
            }
        }
    }

    private func removeInstalled() {
        guard let installed = appState.modelStore.installedModel(id: model.id) else { return }
        let alert = NSAlert()
        if installed.isSharedFromAssistant {
            alert.messageText = "Hide \(model.displayName) from Companion?"
            alert.informativeText = "The shared files stay available in Vamp Assistant. Choose Use shared model in Discover to show it again."
            alert.addButton(withTitle: "Hide")
        } else {
            alert.messageText = "Remove \(model.displayName)?"
            alert.informativeText = installed.basePath != nil || installed.directoryBookmark != nil
                ? "Removes this reference. The model files stay in their original folder."
                : "Deletes \(ByteFormatter.bytes(installed.sizeBytes)) from disk. You can download it again later."
            alert.addButton(withTitle: "Remove")
        }
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            if appState.activeModelID == model.id {
                Task {
                    await appState.deactivate()
                    appState.modelStore.uninstall(installed)
                }
            } else {
                appState.modelStore.uninstall(installed)
            }
        }
    }
}
