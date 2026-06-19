import AVFoundation
import AVKit
import SwiftUI

struct SinglePersonClipView: View {
    @StateObject private var processor = VideoProcessor()
    @State private var showVideoPicker = false

    private let background = Color(red: 0.045, green: 0.045, blue: 0.055)
    private let panel = Color(red: 0.075, green: 0.075, blue: 0.09)
    private let accent = Color(red: 0.78, green: 0.58, blue: 0.64)

    var body: some View {
        NavigationStack {
            ZStack {
                background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        instructionPill
                        videoStage
                        controls
                        resultPanel
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("单人视频剪辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(processor.videoAsset == nil ? "加载视频" : "更换视频") {
                        showVideoPicker = true
                    }
                    .foregroundColor(.white)
                }

                if processor.videoAsset != nil {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("重选目标") {
                            processor.resetSelectionForCurrentVideo()
                        }
                            .foregroundColor(.white.opacity(0.8))
                    }
                }
            }
            .sheet(isPresented: $showVideoPicker) {
                VideoPicker(
                    asset: $processor.videoAsset,
                    didPick: {
                        guard let asset = processor.videoAsset else { return }
                        Task { await processor.loadVideo(asset) }
                    },
                    didFail: { processor.errorMessage = $0 }
                )
            }
            .alert(
                "无法处理视频",
                isPresented: Binding(
                    get: { processor.errorMessage != nil },
                    set: { if !$0 { processor.errorMessage = nil } }
                )
            ) {
                Button("确定", role: .cancel) {
                    processor.errorMessage = nil
                }
            } message: {
                Text(processor.errorMessage ?? "")
            }
        }
        .preferredColorScheme(.dark)
    }

    private var instructionPill: some View {
        HStack(spacing: 7) {
            Image(systemName: instructionIcon)
                .foregroundColor(.yellow)
            Text(processor.statusText)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(panel)
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.28), lineWidth: 1)
        )
        .clipShape(Capsule())
        .padding(.top, 8)
    }

    private var instructionIcon: String {
        switch processor.phase {
        case .loading: return "waveform.path.ecg"
        case .selected: return "checkmark.circle.fill"
        case .tracking: return "scope"
        case .processing: return "wand.and.stars"
        case .completed: return "checkmark.seal.fill"
        case .lost: return "exclamationmark.triangle.fill"
        default: return "hand.tap.fill"
        }
    }

    private var videoStage: some View {
        GeometryReader { geometry in
            let displayRect = VideoCoordinateTransform.aspectFitRect(
                videoSize: processor.videoDisplaySize,
                in: geometry.size
            )

            ZStack {
                Color.black

                if processor.videoAsset != nil {
                    AspectFitPlayerUIView(player: processor.player)
                } else {
                    emptyVideoState
                }

                if processor.phase == .loading {
                    Color.black.opacity(0.55)
                    ProgressView()
                        .scaleEffect(1.25)
                        .tint(.white)
                }

                if processor.phase == .processing {
                    Color.black.opacity(0.72)
                    VStack(spacing: 12) {
                        ProgressView(value: processor.processingProgress)
                            .progressViewStyle(.linear)
                            .tint(accent)
                            .frame(width: min(geometry.size.width * 0.65, 250))
                        Text("\(Int(processor.processingProgress * 100))%")
                            .font(.title3.monospacedDigit().bold())
                        Text(processor.processingMessage)
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.72))
                        Button("取消导出") {
                            processor.cancelSinglePersonClipExport()
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.14), in: Capsule())
                        .foregroundColor(.white)
                    }
                    .foregroundColor(.white)
                }

                boundingBoxes(displayRect: displayRect)
                trackingAreaOverlay(displayRect: displayRect)

                if processor.phase == .selecting || processor.phase == .selected {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            SpatialTapGesture()
                                .onEnded { value in
                                    processor.selectPerson(
                                        at: value.location,
                                        in: geometry.size
                                    )
                                }
                        )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
        }
        .aspectRatio(videoAspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity)
    }

    private var videoAspectRatio: CGFloat {
        guard processor.videoDisplaySize.width > 0,
              processor.videoDisplaySize.height > 0 else {
            return 16 / 9
        }
        return processor.videoDisplaySize.width / processor.videoDisplaySize.height
    }

    private var emptyVideoState: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.3.sequence.fill")
                .font(.system(size: 42))
                .foregroundColor(.white.opacity(0.45))
            Text("加载多人舞蹈视频")
                .font(.headline)
                .foregroundColor(.white.opacity(0.75))
            Button("从相册选择") {
                showVideoPicker = true
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)
        }
    }

    @ViewBuilder
    private func boundingBoxes(displayRect: CGRect) -> some View {
        ForEach(processor.people) { person in
            let rect = VideoCoordinateTransform.visionRectToView(
                person.boundingBox,
                displayRect: displayRect
            )
            let selected = person.id == processor.selectedTrackID
            let tracking = processor.phase == .tracking && selected
            let dimmed = processor.selectedTrackID != nil && !selected

            RoundedRectangle(cornerRadius: 5)
                .fill(selected ? Color.yellow.opacity(0.12) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(
                            selected ? Color.yellow : Color.yellow.opacity(0.85),
                            style: StrokeStyle(
                                lineWidth: selected || tracking ? 3 : 1.5,
                                dash: selected || tracking ? [] : [5, 3]
                            )
                        )
                )
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .opacity(dimmed ? 0.2 : 1)

            Text("\(person.id)")
                .font(.caption2.bold())
                .foregroundColor(.black)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.yellow)
                .clipShape(Capsule())
                .position(
                    x: max(displayRect.minX + 14, rect.minX + 14),
                    y: max(displayRect.minY + 10, rect.minY - 9)
                )
                .opacity(dimmed ? 0.2 : 1)
        }
    }

    @ViewBuilder
    private func trackingAreaOverlay(displayRect: CGRect) -> some View {
        if processor.phase == .selected ||
           processor.phase == .tracking ||
           processor.phase == .processing,
           let targetBox = processor.targetBoundingBox,
           processor.videoDisplaySize.height > 0 {
            let cropRect = VideoCoordinateTransform.visionRectToView(
                processor.trackingArea.cropRect(
                    around: targetBox,
                    sourceAspect:
                        processor.videoDisplaySize.width /
                        processor.videoDisplaySize.height
                ),
                displayRect: displayRect
            )

            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    Color.white.opacity(0.75),
                    style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])
                )
                .frame(width: cropRect.width, height: cropRect.height)
                .position(x: cropRect.midX, y: cropRect.midY)

            Path { path in
                let leftThird = cropRect.minX + cropRect.width / 3
                let rightThird = cropRect.minX + cropRect.width * 2 / 3
                let topThird = cropRect.minY + cropRect.height / 3
                let bottomThird = cropRect.minY + cropRect.height * 2 / 3
                path.move(to: CGPoint(x: leftThird, y: cropRect.minY))
                path.addLine(to: CGPoint(x: leftThird, y: cropRect.maxY))
                path.move(to: CGPoint(x: rightThird, y: cropRect.minY))
                path.addLine(to: CGPoint(x: rightThird, y: cropRect.maxY))
                path.move(to: CGPoint(x: cropRect.minX, y: topThird))
                path.addLine(to: CGPoint(x: cropRect.maxX, y: topThird))
                path.move(to: CGPoint(x: cropRect.minX, y: bottomThird))
                path.addLine(to: CGPoint(x: cropRect.maxX, y: bottomThird))
            }
            .stroke(Color.white.opacity(0.22), lineWidth: 0.8)

            Text("安全区")
                .font(.caption2.weight(.semibold))
                .foregroundColor(.white.opacity(0.72))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.45))
                .clipShape(Capsule())
                .position(
                    x: min(cropRect.maxX - 28, max(cropRect.minX + 28, cropRect.midX)),
                    y: max(cropRect.minY + 14, displayRect.minY + 14)
                )
        }
    }

    private var controls: some View {
        VStack(spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                Text(
                    "\(formattedTime(processor.currentSeconds)) / " +
                    "\(formattedTime(processor.durationSeconds))"
                )
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.8))

                Spacer()

                Text("Previous/Next: find person box")
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.5))
            }

            Slider(
                value: Binding(
                    get: { processor.currentSeconds },
                    set: { processor.updateScrubPosition($0) }
                ),
                in: 0...max(processor.durationSeconds, 0.01),
                onEditingChanged: { editing in
                    if editing {
                        processor.beginScrubbing()
                    } else {
                        processor.endScrubbing()
                    }
                }
            )
            .tint(.white)
            .disabled(
                processor.videoAsset == nil ||
                processor.phase == .loading ||
                processor.phase == .tracking ||
                processor.phase == .processing
            )

            HStack(spacing: 10) {
                transportButton(
                    title: "Prev",
                    systemImage: "backward.end.fill",
                    disabledDuringTracking: true
                ) {
                    processor.step(direction: -1)
                }

                transportButton(
                    title: processor.isPlaying ? "Pause" : "Play",
                    systemImage: processor.isPlaying ? "pause.fill" : "play.fill",
                    disabledDuringTracking: false
                ) {
                    processor.togglePlayback()
                }

                transportButton(
                    title: "Next",
                    systemImage: "forward.end.fill",
                    disabledDuringTracking: true
                ) {
                    processor.step(direction: 1)
                }

                Spacer()

                if processor.phase == .tracking {
                    Text("\(Int(processor.trackingConfidence * 100))%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundColor(.green)
                }
            }

            targetRoleControls

            cameraMotionControls

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 5) {
                    Text("Export ratio（成片比例）")
                        .font(.caption.weight(.semibold))
                    Image(systemName: "questionmark.circle")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.55))
                }

                trackingAreaSelector
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task { await processor.createSinglePersonClip() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: startButtonIcon)
                    Text(startButtonTitle)
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)
            .foregroundColor(
                processor.canStartTracking ? .white : .white.opacity(0.28)
            )
            .background(
                processor.canStartTracking
                    ? accent
                    : Color.white.opacity(0.07)
            )
            .clipShape(Capsule())
            .disabled(!processor.canStartTracking)
        }
        .padding(14)
        .background(panel)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func transportButton(
        title: String,
        systemImage: String,
        disabledDuringTracking: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundColor(.white.opacity(0.82))
        .disabled(
            processor.videoAsset == nil ||
            processor.phase == .loading ||
            processor.phase == .processing ||
            (disabledDuringTracking && processor.phase == .tracking)
        )
    }

    private var targetRoleControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Clip target（剪辑对象）")
                .font(.caption.weight(.semibold))
            Picker("剪辑对象", selection: $processor.targetRole) {
                ForEach(ClipTargetRole.allCases) { role in
                    Text(role.title).tag(role)
                }
            }
            .pickerStyle(.segmented)
            .disabled(processor.phase == .processing)

            if processor.targetRole == .custom {
                TextField("例如：左侧舞者 / 红衣服", text: $processor.customTargetName)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .disabled(processor.phase == .processing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cameraMotionControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Camera motion（镜头模式）")
                .font(.caption.weight(.semibold))
            HStack(spacing: 6) {
                ForEach(CameraMotionOption.allCases) { mode in
                    Button {
                        processor.cameraMotion = mode
                    } label: {
                        VStack(spacing: 2) {
                            Text(mode.title)
                                .font(.system(size: 11, weight: .semibold))
                            Text(mode.subtitle)
                                .font(.system(size: 8))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            processor.cameraMotion == mode
                                ? accent.opacity(0.65)
                                : Color.clear
                        )
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.35), lineWidth: 1)
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(processor.phase == .processing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var trackingAreaSelector: some View {
        HStack(spacing: 6) {
            ForEach(TrackingAreaOption.allCases) { area in
                Button {
                    processor.trackingArea = area
                } label: {
                    VStack(spacing: 2) {
                        Text(area.chineseTitle)
                            .font(.system(size: 11, weight: .semibold))
                        Text(area.englishTitle)
                            .font(.system(size: 8))
                            .lineLimit(1)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        processor.trackingArea == area
                            ? accent.opacity(0.65)
                            : Color.clear
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.35), lineWidth: 1)
                    )
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(
                    processor.phase == .tracking ||
                    processor.phase == .processing
                )
            }
        }
    }

    @ViewBuilder
    private var resultPanel: some View {
        if !processor.clipResults.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    processor.resetSelectionForCurrentVideo()
                } label: {
                    Label("继续剪辑同一视频里的另一人", systemImage: "person.crop.rectangle.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.white)

                if let message = processor.saveSuccessMessage {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.green)
                }

                ForEach(processor.clipResults) { result in
                    clipResultCard(result)
                }
            }
            .padding(14)
            .background(panel)
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    private func clipResultCard(_ result: SinglePersonClipResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("\(result.targetLabel) 已生成", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundColor(.green)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(result.outputSize.width))×\(Int(result.outputSize.height))")
                        .font(.caption.monospacedDigit())
                    Text("\(result.outputPresetLabel) · \(result.cameraMotionLabel)")
                        .font(.caption2)
                }
                .foregroundColor(.white.opacity(0.55))
            }

            ClipResultPlayer(url: result.outputURL)
                .aspectRatio(
                    result.outputSize.width / result.outputSize.height,
                    contentMode: .fit
                )
                .frame(maxHeight: 420)
                .clipShape(RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 0) {
                resultMetric(
                    title: "保留帧",
                    value: "\(result.keptFrameCount)"
                )
                resultMetric(
                    title: "剔除帧",
                    value: "\(result.removedFrameCount)"
                )
                resultMetric(
                    title: "成片时长",
                    value: formattedTime(result.outputDuration)
                )
            }

            HStack(spacing: 10) {
                Button {
                    Task { await processor.saveClipToPhotoLibrary(result) }
                } label: {
                    Label("保存到相册", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)

                ShareLink(item: result.outputURL) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var startButtonIcon: String {
        switch processor.phase {
        case .processing: return "wand.and.stars"
        case .completed: return "checkmark"
        default: return "play.fill"
        }
    }

    private var startButtonTitle: String {
        switch processor.phase {
        case .processing:
            return "Processing（正在剪辑）"
        case .completed:
            return "Clip Completed（剪辑完成）"
        default:
            return "Start Tracking（开始追踪）"
        }
    }

    private func resultMetric(title: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.subheadline.monospacedDigit().bold())
            Text(title)
                .font(.caption2)
                .foregroundColor(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity)
    }

    private func formattedTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00.00" }
        let minutes = Int(seconds) / 60
        let wholeSeconds = Int(seconds) % 60
        let hundredths = Int((seconds - floor(seconds)) * 100)
        return String(
            format: "%02d:%02d.%02d",
            minutes,
            wholeSeconds,
            hundredths
        )
    }
}

private struct ClipResultPlayer: View {
    @State private var player: AVPlayer

    init(url: URL) {
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VideoPlayer(player: player)
            .onDisappear {
                player.pause()
            }
    }
}

private struct AspectFitPlayerUIView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        uiView.playerLayer.player = player
        uiView.playerLayer.videoGravity = .resizeAspect
    }

    final class PlayerContainerView: UIView {
        override static var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }
}

#Preview {
    SinglePersonClipView()
}
