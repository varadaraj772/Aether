import SwiftUI
import AppKit

/// Borderless, floating NSPanel subclass for the Raycast/Spotlight-style Launcher.
/// `canBecomeKey` returns `true` so SwiftUI text fields receive keyboard input immediately
/// without requiring a `.titled` window or an `NSTitlebarContainerView`.
@MainActor
final class LauncherPanel: NSPanel {
  var onCancel: (() -> Void)?

  convenience init(contentRect: NSRect, appState: AppState) {
    self.init(contentRect: contentRect)
    let hostingView = NSHostingView(rootView: LauncherHostView().environmentObject(appState))
    hostingView.wantsLayer = true
    hostingView.layer?.backgroundColor = NSColor.clear.cgColor
    contentView = hostingView
  }

  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    isMovable = true
    isMovableByWindowBackground = true
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    animationBehavior = .none
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func cancelOperation(_ sender: Any?) {
    onCancel?()
  }
}

struct LauncherHostView: View {
  @EnvironmentObject private var appState: AppState

  var body: some View {
    LauncherView()
      .environmentObject(appState)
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

/// Configures the Workspace `NSWindow` only when attached or when `appMode` transitions,
/// avoiding per-render AppKit mutations that cause layout/window glitching.
struct WorkspaceWindowConfigurator: NSViewRepresentable {
  var appMode: AppMode
  var onWindowAvailable: (NSWindow) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    DispatchQueue.main.async {
      guard let window = view.window else { return }
      onWindowAvailable(window)
      if context.coordinator.lastConfiguredMode != appMode {
        context.coordinator.lastConfiguredMode = appMode
        configure(window, mode: appMode)
      }
    }
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    guard context.coordinator.lastConfiguredMode != appMode else { return }
    DispatchQueue.main.async {
      guard let window = nsView.window else { return }
      context.coordinator.lastConfiguredMode = appMode
      configure(window, mode: appMode)
    }
  }

  private func configure(_ window: NSWindow, mode: AppMode) {
    switch mode {
    case .launcher:
      window.orderOut(nil)
    case .workspace:
      window.isOpaque = true
      window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
      window.level = .normal
      window.collectionBehavior = [.managed, .participatesInCycle]
      window.isMovable = true
      window.titlebarAppearsTransparent = false
      window.titleVisibility = .visible
      window.toolbarStyle = .unified
      window.toolbar?.isVisible = true
      window.isMovableByWindowBackground = false
      window.minSize = NSSize(width: 1100, height: 700)
      window.hasShadow = true
      window.backgroundColor = .windowBackgroundColor
      window.standardWindowButton(.closeButton)?.isHidden = false
      window.standardWindowButton(.miniaturizeButton)?.isHidden = false
      window.standardWindowButton(.zoomButton)?.isHidden = false
      window.makeKeyAndOrderFront(nil)
    }
  }

  final class Coordinator {
    var lastConfiguredMode: AppMode?
  }
}
