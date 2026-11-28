import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

@main
struct TaskTimerApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var viewModel = AppViewModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(viewModel: viewModel)
                .onAppear {
                    appDelegate.onTerminate = { [viewModel] in
                        Task { @MainActor in
                            viewModel.shutdown()
                        }
                    }
                }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: viewModel.menuBarIconName)
                if !viewModel.menuBarTitle.isEmpty {
                    Text(viewModel.menuBarTitle)
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("TaskTimer", id: "dashboard") {
            DashboardView(viewModel: viewModel)
        }
        .defaultSize(width: 780, height: 540)
    }
}
