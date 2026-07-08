import SwiftUI
import UniformTypeIdentifiers

struct DuplicateFilesView: View {
    @Environment(FileScanner.self) private var scanner
    @State private var pickingFolder = false
    @State private var selected = Set<URL>()
    @State private var confirmingDelete = false
#if os(macOS)
    @State private var fullDiskAccess = true
#endif

    var body: some View {
        Group {
            switch scanner.phase {
            case .idle:
                EmptyState(
                    icon: "doc.on.doc",
                    title: "Find duplicate files",
                    message: "Pick one or more folders and Cleaner compares file contents byte for byte — names don't matter. Selecting several folders finds duplicates that live across them."
                ) {
                    VStack(spacing: 10) {
                        ScanButton(title: "Choose Folders to Scan", systemImage: "folder.badge.gearshape") {
                            pickingFolder = true
                        }
#if os(macOS)
                        Button("Scan Home Folder") { scanHome() }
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
        .navigationTitle("Duplicate Files")
#if os(macOS)
        .task { fullDiskAccess = FullDiskAccess.granted() }
#endif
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
            Button("Move to Trash — up to \(Format.bytes(selectedBytes))", role: .destructive) {
                deleteSelected()
            }
        } message: {
            Text("Files move to the Trash. One copy of each duplicate always stays — the selection won't let you take the last one.")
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

#if os(macOS)
    private func scanHome() {
        selected.removeAll()
        Task { await scanner.scan(folders: [FileManager.default.homeDirectoryForCurrentUser]) }
    }
#endif

    private var results: some View {
        Group {
            if scanner.duplicateGroups.isEmpty {
                VStack(spacing: 16) {
                    EmptyState(
                        icon: "checkmark.seal",
                        title: "No duplicates in \(scanner.folderName ?? "this folder")",
                        message: "Checked \(scanner.filesSeen) files (\(Format.bytes(scanner.bytesSeen))). Every file's content is unique."
                    )
#if os(macOS)
                    if !fullDiskAccess {
                        FullDiskAccessBanner().frame(maxWidth: 520)
                    }
#endif
                }
            } else {
                List {
#if os(macOS)
                    if !fullDiskAccess {
                        Section { FullDiskAccessBanner() }
                    }
#endif
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(scanner.duplicateGroups.count) duplicate groups in \(scanner.folderName ?? "folder")")
                                    .font(.headline)
                                Text("Up to \(Format.bytes(scanner.wastedBytes)) reclaimable by removing extra copies • \(scanner.filesSeen) files checked")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("One scan powers both Duplicate Files and Large Files — scanning a new folder replaces results in both.")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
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
                                fileRow(file, in: group, isOriginal: file.id == group.files.first?.id)
                            }
                        }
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

    private func fileRow(_ file: ScannedFile, in group: DuplicateFileGroup, isOriginal: Bool) -> some View {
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
            } else if group.files.contains(where: { $0.url != file.url && !selected.contains($0.url) }) {
                // At least one member of the group stays unselected —
                // enforces the "one copy always stays" promise.
                selected.insert(file.url)
            }
        }
    }

    /// Selects every copy except the oldest one in each group — and clears
    /// the keeper if a manual tap had selected it, so the promise holds.
    private func autoSelect() {
        for group in scanner.duplicateGroups {
            if let keeper = group.files.first {
                selected.remove(keeper.url)
            }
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
        // Belt and braces against stale selections: if a whole group is
        // somehow selected, keep its oldest copy.
        var toDelete = Set(selectedFiles.map(\.url))
        for group in scanner.duplicateGroups
        where group.files.allSatisfy({ toDelete.contains($0.url) }) {
            if let keeper = group.files.first {
                toDelete.remove(keeper.url)
            }
        }
        let files = scanner.duplicateGroups.flatMap(\.files).filter { toDelete.contains($0.url) }
        Task {
            let freed = await scanner.delete(files: files)
            CleanupLedger.shared.record(freed: freed)
            selected.removeAll()
        }
    }
}
