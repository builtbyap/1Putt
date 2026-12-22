import SwiftUI

struct AlignmentOverlayView: View {
    var host: String?
    var cameraHeight: CGFloat = 380

    var body: some View {
        AlignmentCameraFeed(host: host, height: cameraHeight)
            .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}
