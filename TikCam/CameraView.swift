import AVFoundation
import SwiftUI

struct CameraView: View {
    @ObservedObject var camera: CameraController
    @State private var focusPoint: CGPoint?
    @State private var isPinching = false

    private var isIdle: Bool { camera.phase == .idle }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if camera.access == .denied {
                deniedView
            } else {
                VStack(spacing: 12) {
                    topBar
                    preview
                    bottomBar
                }
                .padding(.bottom, 8)
            }
        }
        .task { await camera.start() }
        .task(id: camera.message) {
            guard camera.message != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { camera.message = nil }
        }
    }

    // MARK: Top

    private var topBar: some View {
        ZStack {
            if case .recording(let start) = camera.phase {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text(Self.elapsed(from: start, to: context.date))
                        .font(.system(.title3, design: .monospaced).weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(.red, in: RoundedRectangle(cornerRadius: 6))
                }
            } else {
                HStack(spacing: 10) {
                    let shown = camera.activeQuality ?? camera.requestedQuality
                    option(shown.resolution == .uhd ? "4K" : "HD", label: "Resolusi") {
                        $0.resolution = shown.resolution == .uhd ? .hd : .uhd
                    }
                    option("\(shown.fps) fps", label: "Frame per detik") {
                        $0.fps = shown.fps == 60 ? 30 : 60
                    }
                    option(shown.hdr ? "HDR" : "SDR", label: "Rentang warna") {
                        $0.hdr = !shown.hdr
                    }
                }
                .disabled(!isIdle || !camera.isReady)
            }
        }
        .frame(height: 44)
    }

    private func option(_ title: String, label: String,
                        change: @escaping (inout VideoQuality) -> Void) -> some View {
        Button {
            var quality = camera.requestedQuality
            change(&quality)
            camera.setQuality(quality)
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 60, minHeight: 34)
                .background(.white.opacity(0.15), in: Capsule())
                .frame(minHeight: 44)
        }
        .foregroundStyle(.white)
        .accessibilityLabel(label)
        .accessibilityValue(title)
    }

    static func elapsed(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    // MARK: Preview

    private var preview: some View {
        PreviewView(layer: camera.previewLayer)
            .overlay {
                if let focusPoint {
                    Rectangle()
                        .stroke(.yellow, lineWidth: 1.5)
                        .frame(width: 76, height: 76)
                        .position(focusPoint)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) { lensButtons }
            .overlay(alignment: .top) {
                if let message = camera.message {
                    Text(message)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                        .padding()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                camera.focus(atLayerPoint: point)
                focusPoint = point
            }
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        if !isPinching {
                            isPinching = true
                            camera.beginPinch()
                        }
                        camera.pinch(value.magnification)
                    }
                    .onEnded { _ in isPinching = false }
            )
            .task(id: focusPoint) {
                guard focusPoint != nil else { return }
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { focusPoint = nil }
            }
            .aspectRatio(9 / 16, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var lensButtons: some View {
        HStack(spacing: 4) {
            ForEach(camera.lenses, id: \.self) { lens in
                // The lens in use shows the exact zoom, the others their own.
                let isActive = lens == (camera.lenses.last { $0 <= camera.zoom + 0.01 } ?? camera.lenses.first)
                Button {
                    camera.setZoom(lens)
                } label: {
                    Text(Self.zoomLabel(isActive ? camera.zoom : lens) + (isActive ? "×" : ""))
                        .font(.footnote.weight(.semibold))
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.5), in: Circle())
                        .frame(width: 44, height: 44)
                }
                .foregroundStyle(isActive ? .yellow : .white)
            }
        }
        .padding(.bottom, 10)
    }

    static func zoomLabel(_ zoom: CGFloat) -> String {
        let rounded = (zoom * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
    }

    // MARK: Bottom

    private var bottomBar: some View {
        ZStack {
            Button(action: camera.toggleRecording) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 76, height: 76)
                    if camera.phase == .saving || camera.phase == .starting {
                        ProgressView().tint(.white)
                    } else {
                        RoundedRectangle(cornerRadius: isIdle ? 32 : 8)
                            .fill(.red)
                            .frame(width: isIdle ? 64 : 34, height: isIdle ? 64 : 34)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: isIdle)
            }
            .disabled(isIdle && !camera.isReady)
            .accessibilityLabel(isIdle ? "Mulai rekam" : "Berhenti rekam")

            HStack {
                Spacer()
                Button(action: camera.flipCamera) {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.title2)
                        .frame(width: 54, height: 54)
                        .background(.white.opacity(0.15), in: Circle())
                }
                .foregroundStyle(.white)
                .opacity(isIdle ? 1 : 0)
                .disabled(!isIdle || !camera.isReady)
                .accessibilityLabel("Ganti kamera depan atau belakang")
            }
            .padding(.horizontal, 32)
        }
        .frame(height: 92)
    }

    private var deniedView: some View {
        VStack(spacing: 16) {
            Text("TikCam butuh izin kamera")
                .font(.title3.weight(.semibold))
            Text("Buka Pengaturan, lalu aktifkan Kamera untuk TikCam.")
                .multilineTextAlignment(.center)
            Button("Buka Pengaturan") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
    }
}

private struct PreviewView: UIViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer

    final class Container: UIView {
        let preview: AVCaptureVideoPreviewLayer

        init(preview: AVCaptureVideoPreviewLayer) {
            self.preview = preview
            super.init(frame: .zero)
            layer.addSublayer(preview)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> Container { Container(preview: layer) }
    func updateUIView(_ view: Container, context: Context) {}
}
