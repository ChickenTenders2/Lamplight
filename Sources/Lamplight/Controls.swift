import SwiftUI

final class ControlsModel: ObservableObject {
    @Published var playback = Playback()
    @Published var visible = false
    var spotify: Spotify?
}

/// Transport bar shown in window mode while the mouse is moving.
struct ControlsView: View {
    @ObservedObject var model: ControlsModel
    @State private var drag: Double?

    var body: some View {
        VStack {
            Spacer()
            if let track = model.playback.track {
                let show = model.visible || drag != nil
                Group {
                    // Only exists while shown, so the clock isn't redrawn for nobody.
                    if show { TimelineView(.periodic(from: .now, by: 0.5)) { _ in bar(track) }.transition(.opacity) }
                }
                .animation(.easeInOut(duration: 0.3), value: show)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 36)
    }

    private func bar(_ track: Track) -> some View {
        let pos = drag ?? model.playback.livePosition
        return HStack(spacing: 18) {
            button("backward.fill", "Previous") { model.spotify?.previous() }
            button(model.playback.status == .playing ? "pause.fill" : "play.fill", "Play or pause", size: 22) { model.spotify?.playPause() }
            button("forward.fill", "Next") { model.spotify?.next() }
            Text(time(pos)).frame(width: 44, alignment: .trailing)
            Slider(value: Binding(get: { pos }, set: { drag = $0 }), in: 0...max(track.duration, 1)) { editing in
                if !editing, let d = drag {
                    model.spotify?.seek(to: d)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { drag = nil }
                }
            }
            .frame(width: 280).tint(.white.opacity(0.85)).accessibilityLabel("Song position")
            Text(time(track.duration)).frame(width: 44, alignment: .leading)
        }
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 22).padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    private func button(_ icon: String, _ label: String, size: CGFloat = 15, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: size)).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
    private func time(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}
