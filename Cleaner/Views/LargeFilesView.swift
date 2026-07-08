import SwiftUI

struct LargeFilesView: View {
    @Environment(FileScanner.self) private var scanner
    @State private var pickingFolder = false
    @State private var selected = Set<URL>()
    @State private var confirmingDelete = false

    var body: some View {
        Group {
            switch scanner.phase {
            case .idle:
                EmptyState(
                    icon: "shippingbox",
                    title: "Find your biggest files",
                    message: "Large files free the most space with the least work. Pick a folder — old videos, installers, and archives usually top the list."
                ) {
                    VStack(spacing: 10) {
                        ScanButton(title: "Choose Folders to Scan", systemImage: "folder.badge.gearshape") {
                            pickingFolder = true
                        }
#if os(macOS)
                        Button("Scan Home Folder") {
                            selected.removeAll()
                            Task { await scanner.scan(folders: [FileManager.default.homeDirectoryForCurrentUser]) }
                        }
#endif
                    }
                }
            case .scanning:
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Scanning \(scanner.folderName ?? "folder")…")
                        .font(.subheadline.weight(.medium))
                    Text(scanner.progressText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                    Button("Cancel") { scanner.cancel() }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done:
                results
            }
        }
        .navigationTitle("Large Files")
        .toolbar {
            if scanner.phase == .done {
                ToolbarItem(placement: .automatic) {
                    Button("Scan Other Folders", systemImage: "folder.badge.gearshape") {
                        pickingFolder = true
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $pickingFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                selected.removeAll()
                Task { await scanner.scan(folders: urls) }
            }
        }
        .confirmationDialog(
            "Delete \(selected.count) files?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Move to Trash — free \(Format.bytes(selectedBytes))", role: .destructive) {
                deleteSelected()
            }
        }
        .alert("Some files couldn't be deleted", isPresented: errorBinding) {
            Button("OK") { scanner.lastError = nil }
        } message: {
            Text(scanner.lastError ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { scanner.lastError != nil },
            set: { if !$0 { scanner.lastError = nil } }
        )
    }

    private var results: some View {
        Group {
            if scanner.largeFiles.isEmpty {
                EmptyState(
                    icon: "checkmark.seal",
                    title: "Nothing oversized here",
                    message: "No files over 25 MB in \(scanner.folderName ?? "this folder")."
                )
            } else {
                List {
                    Section {
                        ForEach(scanner.largeFiles) { file in
                            row(file)
                        }
                    } header: {
                        Text("\(scanner.largeFiles.count) files over 25 MB in \(scanner.folderName ?? "folder")")
                    } footer: {
                        Text("One scan powers both Duplicate Files and Large Files — scanning a new folder replaces results in both.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if !selected.isEmpty {
                        DeleteBar(
                            count: selected.count,
                            bytes: selectedBytes,
                            noun: "files",
                            verb: "Move to Trash"
                        ) {
                            confirmingDelete = true
                        }
                    }
                }
            }
        }
    }

    private func row(_ file: ScannedFile) -> some View {
        let isSelected = selected.contains(file.url)
        return HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Theme.accent : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                Text(file.url.deletingLastPathComponent().path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(Format.bytes(file.size))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected {
                selected.remove(file.url)
            } else {
                selected.insert(file.url)
            }
        }
#if os(macOS)
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            }
        }
#endif
    }

    private var selectedBytes: Int64 {
        scanner.largeFiles.filter { selected.contains($0.url) }.map(\.size).reduce(0, +)
    }

    private func deleteSelected() {
        let files = scanner.largeFiles.filter { selected.contains($0.url) }
        Task {
            let freed = await scanner.delete(files: files)
            CleanupLedger.shared.record(freed: freed)
            selected.removeAll()
        }
    }
}
