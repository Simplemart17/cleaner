import SwiftUI

enum AppSection: String, Hashable, CaseIterable, Identifiable {
    case dashboard
#if os(macOS)
    case smartScan
#endif
    case photos
    case duplicateFiles
    case largeFiles
#if os(macOS)
    case storageMap
    case caches
    case systemData
    case uninstaller
    case startupItems
    case maintenance
#endif
    case system
    case history
    case diagnostics
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "Overview"
#if os(macOS)
        case .smartScan: return "Smart Scan"
#endif
        case .photos: return "Photos"
        case .duplicateFiles: return "Duplicate Files"
        case .largeFiles: return "Large Files"
#if os(macOS)
        case .storageMap: return "Storage Map"
        case .caches: return "Caches & Junk"
        case .systemData: return "System Data"
        case .uninstaller: return "Uninstall Apps"
        case .startupItems: return "Startup Items"
        case .maintenance: return "Maintenance"
#endif
        case .system: return "Performance"
        case .history: return "History"
        case .diagnostics: return "Diagnostics"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.50percent"
#if os(macOS)
        case .smartScan: return "sparkles"
#endif
        case .photos: return "photo.on.rectangle.angled"
        case .duplicateFiles: return "doc.on.doc"
        case .largeFiles: return "shippingbox"
#if os(macOS)
        case .storageMap: return "square.grid.3x3.topleft.filled"
        case .caches: return "trash.slash"
        case .systemData: return "internaldrive"
        case .uninstaller: return "xmark.bin"
        case .startupItems: return "power"
        case .maintenance: return "wrench.and.screwdriver"
#endif
        case .system: return "cpu"
        case .history: return "clock.arrow.circlepath"
        case .diagnostics: return "stethoscope"
        case .settings: return "gearshape"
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
#if os(macOS)
                    row(.smartScan)
#endif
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
                    row(.maintenance)
#endif
                    row(.system)
                }
                Section {
                    row(.history)
                    row(.diagnostics)
                    row(.settings)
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
#if os(macOS)
        case .smartScan: SmartScanView()
#endif
        case .photos: PhotosView()
        case .duplicateFiles: DuplicateFilesView()
        case .largeFiles: LargeFilesView()
#if os(macOS)
        case .storageMap: StorageMapView()
        case .caches: CachesView()
        case .systemData: SystemDataView()
        case .uninstaller: UninstallAppsView()
        case .startupItems: StartupItemsView()
        case .maintenance: MaintenanceView()
#endif
        case .system: SystemView()
        case .history: HistoryView()
        case .diagnostics: DiagnosticsView()
        case .settings: SettingsView()
        }
    }
}
