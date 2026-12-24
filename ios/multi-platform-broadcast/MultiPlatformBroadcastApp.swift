import SwiftUI

@main
struct MultiPlatformBroadcastApp: App {
    @AppStorage("deviceID") private var deviceID: String = ""

    var body: some Scene {
        WindowGroup {
            if deviceID.isEmpty {
                PairView()
            } else {
                CameraView()
            }
        }
    }
}
