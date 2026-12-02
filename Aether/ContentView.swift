import SwiftUI

struct ContentView: View {
  @EnvironmentObject private var appState: AppState

  var body: some View {
    ZStack {
      WindowConfigurator(appMode: appState.appMode, isDark: appState.isDark)

      Group {
        switch appState.appMode {
        case .launcher:
          LauncherView()
            .containerBackground(.clear, for: .window)
        case .workspace:
          WorkspaceView()
            .containerBackground(.clear, for: .window)
        }
      }
    }
    .background(Color.clear)
    .alert(
      "Error",
      isPresented: Binding(
        get: { appState.backendError != nil },
        set: { if !$0 { appState.backendError = nil } }
      )
    ) {
      Button("Retry") {
        appState.backendError = nil
        Task { await appState.recoverBackend() }
      }
      Button("OK", role: .cancel) { appState.backendError = nil }
    } message: {
      Text(appState.backendError ?? "")
    }
    .onAppear {
      Task { @MainActor in
        NSApp.activate(ignoringOtherApps: true)
        appState.bootstrap()
        if appState.appMode == .launcher {
          appState.prepareLauncherWindow()
          appState.requestSearchFocus()
        }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
      appState.shutdown()
    }
    .onReceive(NotificationCenter.default.publisher(for: .aetherBackendTerminated)) { _ in
      Task { await appState.recoverBackend() }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
      Task { @MainActor in appState.updateTheme() }
    }
    .sheet(isPresented: $appState.showPrivacySheet) {
      PrivacyView()
    }
    .sheet(isPresented: $appState.showDuplicateSheet) {
      DuplicatesView()
        .environmentObject(appState)
    }
    .sheet(isPresented: $appState.showOnboarding) {
      OnboardingView()
        .environmentObject(appState)
    }
  }
}

struct WorkspaceView: View {
  @EnvironmentObject private var appState: AppState
  @State private var isDropTargeted = false

  var body: some View {
    NavigationSplitView {
      FoldersPanelView()
        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
    } content: {
      ResultsPanelView()
        .navigationSplitViewColumnWidth(min: 340, ideal: 440)
    } detail: {
      PreviewPanelView()
    }
    .searchable(text: $appState.searchQuery, placement: .toolbar, prompt: searchPlaceholder)
    .navigationTitle("Aether")
    .navigationSubtitle(workspaceSubtitle)
    .toolbar {
      ToolbarItem(placement: .navigation) {
        Button {
          appState.openLauncher()
        } label: {
          Label("Launcher", systemImage: "rectangle.tophalf.inset.filled")
        }
        .help("Back to compact launcher (Esc)")
      }

      ToolbarItemGroup(placement: .primaryAction) {
        if appState.isIndexing {
          ProgressView(
            value: Double(appState.indexProgressCurrent),
            total: Double(max(appState.indexProgressTotal, 1))
          )
          .progressViewStyle(.circular)
          .controlSize(.small)
          .help(appState.statusMessage)

          Button("Cancel") { appState.cancelIndexing() }
            .help("Cancel indexing")
        } else if appState.isStartingBackend || !appState.searchReady {
          ProgressView()
            .controlSize(.small)
        }

        if !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Button {
            appState.saveCurrentSearch(name: appState.searchQuery)
          } label: {
            Label("Save Search", systemImage: "bookmark")
          }
          .help("Save search")
        }

        Button {
          appState.toggleLiveSync()
        } label: {
          Label(
            "Live Sync",
            systemImage: appState.liveSyncEnabled
              ? "arrow.triangle.2.circlepath.circle.fill"
              : "arrow.triangle.2.circlepath"
          )
        }
        .tint(appState.liveSyncEnabled ? .green : nil)
        .help(appState.liveSyncEnabled ? "Live sync on" : "Live sync off")

        Menu {
          Button("Index Selected") { appState.indexSelectedFolder() }
            .disabled(appState.isIndexing || appState.selectedFolder == nil)
          Button("Index All") { appState.indexAllFolders() }
            .disabled(appState.isIndexing)
          Divider()
          Button("Find Duplicates") { Task { await appState.loadDuplicates() } }
          Button("Privacy") { appState.showPrivacySheet = true }
          if !appState.backendReady && !appState.isStartingBackend {
            Divider()
            Button("Retry Backend") { Task { await appState.recoverBackend() } }
          }
        } label: {
          Label("More", systemImage: "ellipsis.circle")
        }
      }
    }
    .folderDropTarget(isTargeted: $isDropTargeted)
    .onKeyPress(.escape) {
      Task { @MainActor in
        if appState.isQuickLookOpen {
          appState.closeQuickLook()
        } else {
          appState.openLauncher()
        }
      }
      return .handled
    }
    .onKeyPress(.upArrow) {
      Task { @MainActor in
        appState.moveLauncherSelection(delta: -1)
      }
      return .handled
    }
    .onKeyPress(.downArrow) {
      Task { @MainActor in
        appState.moveLauncherSelection(delta: 1)
      }
      return .handled
    }
    .onKeyPress(.space) {
      guard appState.selectedResult != nil else { return .ignored }
      appState.toggleQuickLookForSelectedResult()
      return .handled
    }
    .onKeyPress(.return) {
      guard !appState.filteredResults.isEmpty else { return .ignored }
      Task { @MainActor in
        appState.activateLauncherSelection()
      }
      return .handled
    }
  }

  private var workspaceSubtitle: String {
    if appState.isIndexing && appState.indexProgressTotal > 0 {
      return "\(appState.statusMessage) (\(appState.indexProgressCurrent)/\(appState.indexProgressTotal))"
    }
    return appState.statusMessage
  }

  private var searchPlaceholder: String {
    if appState.isStartingBackend || !appState.backendReady {
      return appState.statusMessage.hasPrefix("Starting")
        || appState.statusMessage.hasPrefix("Restarting")
        || appState.statusMessage.hasPrefix("Downloading")
        || appState.statusMessage.hasPrefix("Loading")
        ? appState.statusMessage
        : "Starting backend…"
    }
    if !appState.searchReady {
      return appState.statusMessage.hasPrefix("Downloading")
        || appState.statusMessage.hasPrefix("Loading")
        || appState.statusMessage.hasPrefix("Search model")
        ? appState.statusMessage
        : "Loading search model…"
    }
    if appState.searchScopeSelectedFolder, let folder = appState.selectedFolder {
      return "Search in \(appState.folderStore.displayName(for: folder))…"
    }
    return "Search indexed folders…"
  }
}

#Preview {
  ContentView()
    .environmentObject(AppState())
    .frame(width: 1200, height: 800)
}
