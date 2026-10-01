import SwiftUI

@main
struct FadersApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The UI lives in a status item panel owned by the app delegate.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = MixerModel()
    private var panelController: StatusPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        panelController = StatusPanelController(model: model)
        #if DEBUG
        DebugSnapshot.runIfRequested(model: model)
        panelController?.runSelfTestIfRequested()
        DemoVideo.runIfRequested(model: model)
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }
}
