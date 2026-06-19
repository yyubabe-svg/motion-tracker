import SwiftUI
import AVKit

/// Simple video player view for side-by-side comparison
/// Shows "参考" / "练习" labels overlaid on the left/right halves
struct VideoPlayerView: View {
    let asset: AVAsset?

    var body: some View {
        if let asset {
            ZStack(alignment: .topLeading) {
                VideoPlayer(player: AVPlayer(playerItem: AVPlayerItem(asset: asset)))
                    .edgesIgnoringSafeArea(.all)
                    .navigationTitle("对比视频")
                    .navigationBarTitleDisplayMode(.inline)

                // Side labels
                HStack(spacing: 0) {
                    Label("参考", systemImage: "video")
                        .font(.caption.bold())
                        .padding(6)
                        .background(.ultraThinMaterial)
                        .cornerRadius(6)
                        .padding(8)
                    Spacer()
                    Label("练习", systemImage: "figure.dance")
                        .font(.caption.bold())
                        .padding(6)
                        .background(.ultraThinMaterial)
                        .cornerRadius(6)
                        .padding(8)
                }
            }
        } else {
            Text("视频不可用")
                .foregroundColor(.secondary)
        }
    }
}
