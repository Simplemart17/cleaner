import SwiftUI

enum AppSection: String, Hashable, CaseIterable, Identifiable {
    case dashboard
    case photos
    case duplicateFiles
    case largeFiles
#if os(macOS)
    case storageMap
    case caches
    case systemData
    case uninstaller
    case startupItems
#endif
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "Overview"
        case .photos: return "Photos"
        case .duplicateFiles: return "Duplicate Files"
        case .largeFiles: return "Large Files"
#if os(macOS)
        case .storageMap: return "Storage Map"
        case .caches: return "Caches & Junk"
        case .systemData: return "System Data"
        case .uninstaller: return "Uninstall Apps"
        case .startupItems: return "Startup Items"
#endif
        case .system: return "Performance"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.50percent"
        case .photos: return "photo.on.rectangle.angled"
        case .duplicateFiles: return "doc.on.doc"
        case .largeFiles: return "shippingbox"
#if os(macOS)
        case .storageMap: return "square.grid.3x3.topleft.filled"
        case .caches: return "trash.slash"
        case .systemData: return "internaldrive"
        case .uninstaller: return "xmark.bin"
        case .startupItems: return "power"
#endif
        case .system: return "cpu"
        }
    }
}

struct ContentView: View {
    @State private var selection: AppSection? = .dashboard

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    row(.dashboard)
                }
                Section("Free up space") {
                    row(.photos)
                    row(.duplicateFiles)
                    row(.largeFiles)
#if os(macOS)
                    row(.storageMap)
                    row(.caches)
                    row(.systemData)
                    row(.uninstaller)
#endif
                }
                Section("Speed") {
#if os(macOS)
                    row(.startupItems)
#endif
                    row(.system)
                }
            }
            .navigationTitle("Cleaner")
#if os(macOS)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
#endif
        } detail: {
            NavigationStack {
                detailView
                    .toolbar {
                        ToolbarItem(placement: .automatic) {
                            ReclaimedTicker()
                        }
                    }
            }
        }
    }

    private func row(_ section: AppSection) -> some View {
        Label(section.title, systemImage: section.icon)
            .tag(section)
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection ?? .dashboard {
        case .dashboard: DashboardView(selection: $selection)
        case .photos: PhotosView()
        case .duplicateFiles: DuplicateFilesView()
        case .largeFiles: LargeFilesView()
#if os(macOS)
        case .storageMap: StorageMapView()
        case .caches: CachesView()
        case .systemData: SystemDataView()
        case .uninstaller: UninstallAppsView()
        case .startupItems: StartupItemsView()
#endif
        case .system: SystemView()
        }
    }
}
