import SwiftUI

@main
struct TikCamApp: App {
    @StateObject private var camera = CameraController()

    var body: some Scene {
        WindowGroup {
            CameraView(camera: camera)
                .preferredColorScheme(.dark)
                .statusBarHidden()
        }
    }
}
