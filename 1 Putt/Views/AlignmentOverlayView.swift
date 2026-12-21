import SwiftUI

struct AlignmentOverlayView: View {
    var cameraImage: UIImage?
    var cameraHeight: CGFloat = 380

    private var targetSize: CGFloat { min(180, cameraHeight * 0.62) }

    var body: some View {
        ZStack {
            if let image = cameraImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(height: cameraHeight)
                    .clipped()
                    .cornerRadius(16)
            } else {
                ZStack {
                    Color.black
                    VStack(spacing: 8) {
                        ProgressView()
                            .tint(.white)
                        Text("Connecting to Alignment Camera...")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.7))
                    }
                }
                .frame(height: cameraHeight)
                .cornerRadius(16)
            }

            RoundedRectangle(cornerRadius: 16)
                .stroke(style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                .foregroundColor(.yellow)
                .frame(width: targetSize, height: targetSize)
                .overlay(
                    VStack {
                        Rectangle()
                            .fill(Color.yellow)
                            .frame(width: 2, height: 16)
                        Spacer()
                        Rectangle()
                            .fill(Color.yellow)
                            .frame(width: 2, height: 16)
                    }
                )
                .overlay(
                    HStack {
                        Rectangle()
                            .fill(Color.yellow)
                            .frame(width: 16, height: 2)
                        Spacer()
                        Rectangle()
                            .fill(Color.yellow)
                            .frame(width: 16, height: 2)
                    }
                )

            VStack {
                Spacer()
                Text("PLACE GOLF BALL INSIDE TARGET BOX")
                    .font(.caption2)
                    .fontWeight(.bold)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.75))
                    .foregroundColor(.yellow)
                    .cornerRadius(8)
                    .padding(.bottom, min(12, cameraHeight * 0.06))
            }
        }
        .padding(.horizontal)
        .shadow(color: Color.black.opacity(0.1), radius: 10, x: 0, y: 5)
    }
}
