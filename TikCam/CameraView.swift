import AVFoundation
import SwiftUI

struct CameraView: View {
    @ObservedObject var camera: CameraController
    @State private var focusPoint: CGPoint?
    @State private var isPinching = false
    @State private var isChoosingDuration = false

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
            if case .recording(let start, let limit) = camera.phase {
                TimelineView(.periodic(from: start, by: limit == nil ? 1 : 0.1)) { context in
                    let elapsed = context.date.timeIntervalSince(start)
                    Text(limit.map { CaptureTiming.remainingLabel($0 - elapsed) }
                        ?? Self.elapsed(from: start, to: context.date))
                        .font(.title.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 2)
                        .background(.red, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel(limit == nil ? "Lama rekaman" : "Sisa waktu")
                }
            } else if isIdle {
                let shown = camera.activeQuality ?? camera.requestedQuality
                HStack(spacing: 14) {
                    Text("1080p · \(shown.fps) fps")
                        .font(.subheadline.weight(.semibold))
                    Button {
                        camera.setHDR(!shown.hdr)
                    } label: {
                        Text(shown.hdr ? "HDR" : "SDR")
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 60, minHeight: 34)
                            .background(.white.opacity(0.15), in: Capsule())
                            .frame(minHeight: 44)
                    }
                    .accessibilityLabel("Rentang warna")
                    .accessibilityValue(shown.hdr ? "HDR" : "SDR")
                    .disabled(!camera.isReady)
                }
                .foregroundStyle(.white)
            }
        }
        .frame(height: 44)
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
            .overlay { countdownOverlay }
            .overlay(alignment: .bottom) { lensButtons }
            .overlay(alignment: .topTrailing) { if isIdle { timingButtons } }
            .overlay(alignment: .top) { durationBar }
            .overlay(alignment: .top) {
                if let message = camera.message {
                    Text(message)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                        .padding()
                        .padding(.horizontal, 60)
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

    /// Large enough to read from where the phone is filming.
    @ViewBuilder private var countdownOverlay: some View {
        if case .countdown(let seconds) = camera.phase {
            CountdownRing(seconds: seconds)
                .id(seconds) // Each second starts with a full ring.
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var durationBar: some View {
        if case .recording(let start, let limit?) = camera.phase {
            TimelineView(.animation) { context in
                let progress = min(max(context.date.timeIntervalSince(start) / limit, 0), 1)
                GeometryReader { area in
                    Rectangle().fill(.white.opacity(0.3))
                    Rectangle().fill(.red).frame(width: area.size.width * progress)
                }
            }
            .frame(height: 8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var timingButtons: some View {
        VStack(spacing: 12) {
            Menu {
                Picker("Timer", selection: $camera.timing.countdown) {
                    ForEach(CaptureTiming.countdowns, id: \.self) { Text(CaptureTiming.countdownLabel($0)) }
                }
            } label: {
                timingLabel("timer", title: "Timer", value: CaptureTiming.countdownLabel(camera.timing.countdown),
                            isOn: camera.timing.countdown > 0)
            }
            Menu {
                Picker("Durasi", selection: $camera.timing.duration) {
                    ForEach(CaptureTiming.durations, id: \.self) { Text(CaptureTiming.durationLabel($0)) }
                }
                Button("Atur sendiri…") { isChoosingDuration = true }
            } label: {
                timingLabel("stopwatch", title: "Durasi", value: CaptureTiming.durationLabel(camera.timing.duration),
                            isOn: camera.timing.duration > 0)
            }
        }
        .padding(10)
        .sheet(isPresented: $isChoosingDuration) {
            DurationPicker(seconds: $camera.timing.duration)
        }
    }

    private func timingLabel(_ icon: String, title: String, value: String, isOn: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.caption2)
            Text(value).font(.caption2.weight(.bold)).multilineTextAlignment(.center)
        }
        .frame(width: 58)
        .padding(.vertical, 8)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .foregroundStyle(isOn ? .yellow : .white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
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
                    } else if case .countdown = camera.phase {
                        Image(systemName: "xmark").font(.title.weight(.bold)).foregroundStyle(.white)
                    } else {
                        RoundedRectangle(cornerRadius: isIdle ? 32 : 8)
                            .fill(.red)
                            .frame(width: isIdle ? 64 : 34, height: isIdle ? 64 : 34)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: isIdle)
            }
            .disabled(isIdle && !camera.isReady)
            .accessibilityLabel(recordLabel)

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

    private var recordLabel: String {
        switch camera.phase {
        case .idle: "Mulai rekam"
        case .countdown: "Batalkan hitung mundur"
        case .starting, .recording, .saving: "Berhenti rekam"
        }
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

private struct CountdownRing: View {
    let seconds: Int
    @State private var remaining: CGFloat = 1

    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.35))
            Circle().stroke(.white.opacity(0.25), lineWidth: 12)
            Circle()
                .trim(from: 0, to: remaining)
                .stroke(.yellow, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(seconds)")
                .font(.system(size: 170, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .padding(20)
        }
        .foregroundStyle(.white)
        .frame(width: 260, height: 260)
        .onAppear {
            withAnimation(.linear(duration: 1)) { remaining = 0 }
        }
    }
}

/// Minutes and seconds, from 1 second to 10 minutes.
private struct DurationPicker: View {
    @Binding var seconds: Int
    @Environment(\.dismiss) private var dismiss
    @State private var minutes = 0
    @State private var rest = 0

    private var total: Int { minutes * 60 + rest }

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                Picker("Menit", selection: $minutes) {
                    ForEach(0...CaptureTiming.longestDuration / 60, id: \.self) { Text("\($0) menit") }
                }
                Picker("Detik", selection: $rest) {
                    ForEach(0..<60, id: \.self) { Text("\($0) detik") }
                }
            }
            .pickerStyle(.wheel)
            .navigationTitle("Durasi video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Batal") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pakai") {
                        seconds = total
                        dismiss()
                    }
                    .disabled(total == 0)
                }
            }
        }
        .onChange(of: total) {
            // 10 minutes is the longest, so nothing can be added to it.
            if total > CaptureTiming.longestDuration { rest = 0 }
        }
        .onAppear {
            minutes = seconds / 60
            rest = seconds % 60
        }
        .presentationDetents([.height(320)])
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
