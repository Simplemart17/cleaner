import SwiftUI
import UniformTypeIdentifiers

struct DuplicateFilesView: View {
    @Environment(FileScanner.self) private var scanner
    @State private var pickingFolder = false
    @State private var selected = Set<URL>()
    @State private var confirmingDelete = false

    var body: some View {
        Group {
            switch scanner.phase {
            case .idle:
                EmptyState(
                    icon: "doc.on.doc",
                    title: "Find duplicate files",
                    message: "Pick a folder and Cleaner compares file contents byte for byte — names don't matter. Works on Documents, Downloads, iCloud Drive, or a whole home folder."
                )
                .overlay(alignment: .bottom) {
                    ScanButton(title: "Choose Folder to Scan", systemImage: "folder.badge.gearshape") {
                        pickingFolder = true
                    }
                    .padding(.bottom, 60)
                }
            case .scanning:
                VStack(spacing: 14) {
                    ProgressView()
                    Text(scanner.progressText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done:
                results
            }
        }
        .navigationTitle("Duplicate Files")
        .toolbar {
            if scanner.phase == .done {
                ToolbarItem(placement: .automatic) {
                    Button("Scan Another Folder", systemImage: "folder.badge.gearshape") {
                        pickingFolder = true
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $pickingFolder,
            allowedContentTypes: [.folder]
        ) { result in
            if case .success(let url) = result {
                selected.removeAll()
                Task { await scanner.scan(folder: url) }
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
        } message: {
            Text("Files are moved to the Trash when possible. One copy of each duplicate always stays.")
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
            if scanner.duplicateGroups.isEmpty {
                EmptyState(
                    icon: "checkmark.seal",
                    title: "No duplicates in \(scanner.folderName ?? "this folder")",
                    message: "Checked \(scanner.filesSeen) files (\(Format.bytes(scanner.bytesSeen))). Every file's content is unique."
                )
            } else {
                List {
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(scanner.duplicateGroups.count) duplicate groups in \(scanner.folderName ?? "folder")")
                                    .font(.headline)
                                Text("\(Format.bytes(scanner.wastedBytes)) wasted by extra copies • \(scanner.filesSeen) files checked")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Select extra copies") {
                                autoSelect()
                            }
                            .font(.subheadline)
                        }
                        .padding(.vertical, 4)
                    }
                    ForEach(scanner.duplicateGroups) { group in
                        Section("\(group.files.count) copies • \(Format.bytes(group.fileSize)) each") {
                            ForEach(group.files) { file in
                                fileRow(file, isOriginal: file.id == group.files.first?.id)
                            }
                        }
                    }
                }
                .overlay(alignment: .bottom) {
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

    private func fileRow(_ file: ScannedFile, isOriginal: Bool) -> some View {
        let isSelected = selected.contains(file.url)
        return HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Theme.accent : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(file.name).font(.body)
                    if isOriginal {
                        Text("Oldest")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.accentSoft, in: Capsule())
                            .foregroundStyle(Theme.accent)
                    }
                }
                Text(file.url.deletingLastPathComponent().path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(file.modified, format: .dateTime.day().month().year())
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected {
                selected.remove(file.url)
            } else {
                selected.insert(file.url)
            }
        }
    }

    /// Selects every copy except the oldest one in each group.
    private func autoSelect() {
        for group in scanner.duplicateGroups {
            for file in group.files.dropFirst() {
                selected.insert(file.url)
            }
        }
    }

    private var selectedFiles: [ScannedFile] {
        scanner.duplicateGroups.flatMap(\.files).filter { selected.contains($0.url) }
    }

    private var selectedBytes: Int64 {
        selectedFiles.map(\.size).reduce(0, +)
    }

    private func deleteSelected() {
        let files = selectedFiles
        Task {
            let freed = await scanner.delete(files: files)
            CleanupLedger.shared.record(freed: freed)
            selected.removeAll()
        }
    }
}
