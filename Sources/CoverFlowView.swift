import SwiftUI
import UIKit

struct CoverFlowView: View {
    let tracks: [Track]
    @Binding var currentIndex: Int
    let coverProvider: (Track) -> UIImage?
    let onSelectIndex: (Int) -> Void
    let onLongPressCenter: (Track) -> Void

    @State private var scrollPosition: CGFloat = 0
    @State private var dragOffset: CGFloat = 0
    @State private var lastHapticIndex: Int = 0

    private let dragStep: CGFloat = 155
    private let haptic = UISelectionFeedbackGenerator()

    private var maxIndex: CGFloat {
        CGFloat(max(tracks.count - 1, 0))
    }

    private var effectivePosition: CGFloat {
        let raw = scrollPosition - dragOffset / dragStep
        if raw < 0 {
            return raw * 0.25
        } else if raw > maxIndex {
            return maxIndex + (raw - maxIndex) * 0.25
        }
        return raw
    }

    var body: some View {
        GeometryReader { geo in
            let coverSize = min(geo.size.width * 0.60, 232)
            let centerIndex = max(0, min(tracks.count - 1, Int(round(effectivePosition))))
            let low = max(0, centerIndex - 4)
            let high = min(tracks.count - 1, centerIndex + 4)

            ZStack {
                if !tracks.isEmpty {
                    ForEach(low...high, id: \.self) { index in
                        coverItem(index: index, size: coverSize)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        dragOffset = value.translation.width
                        let nearest = max(0, min(tracks.count - 1, Int(round(effectivePosition))))
                        if nearest != lastHapticIndex {
                            haptic.selectionChanged()
                            lastHapticIndex = nearest
                        }
                    }
                    .onEnded { value in
                        let predicted = scrollPosition - value.predictedEndTranslation.width / dragStep
                        let current = scrollPosition - value.translation.width / dragStep
                        let blended = (current * 0.55) + (predicted * 0.45)
                        let target = max(0, min(tracks.count - 1, Int(round(blended))))

                        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
                            scrollPosition = CGFloat(target)
                            dragOffset = 0
                        }
                        lastHapticIndex = target
                        if target != currentIndex {
                            currentIndex = target
                            onSelectIndex(target)
                        }
                    }
            )
        }
        .onAppear {
            haptic.prepare()
            let clamped = max(0, min(tracks.count - 1, currentIndex))
            scrollPosition = CGFloat(clamped)
            lastHapticIndex = clamped
        }
        .onChange(of: currentIndex) { newIndex in
            let clamped = max(0, min(tracks.count - 1, newIndex))
            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                scrollPosition = CGFloat(clamped)
            }
            lastHapticIndex = clamped
        }
        .onChange(of: tracks.count) { newCount in
            let clamped = max(0, min(newCount - 1, currentIndex))
            scrollPosition = CGFloat(clamped)
            lastHapticIndex = clamped
        }
    }

    @ViewBuilder
    private func coverItem(index: Int, size: CGFloat) -> some View {
        let track = tracks[index]
        let d = CGFloat(index) - effectivePosition
        let absD = abs(d)

        let angle = -Double(tanh(Double(d) * 1.25)) * 56.0
        let xOffset = CGFloat(tanh(Double(d) * 1.15)) * (size * 0.52) + d * (size * 0.21)
        let scale = max(0.76, 1.0 - min(absD, 1.4) * 0.16)
        let opacity: Double = absD > 3.6 ? 0 : (absD > 2.4 ? Double(1.0 - (absD - 2.4) / 1.2) : 1.0)
        let isCenter = absD < 0.35

        VStack(spacing: 0) {
            coverArtwork(for: track, size: size)
                .shadow(color: Color.black.opacity(isCenter ? 0.28 : 0.16), radius: isCenter ? 14 : 6, x: 0, y: 8)

            coverArtwork(for: track, size: size)
                .scaleEffect(y: -1)
                .frame(width: size, height: 42, alignment: .top)
                .clipped()
                .opacity(0.28)
                .mask(
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
        .rotation3DEffect(
            .degrees(angle),
            axis: (x: 0, y: 1, z: 0),
            perspective: 0.45
        )
        .scaleEffect(scale)
        .offset(x: xOffset, y: 14)
        .zIndex(100.0 - Double(absD))
        .opacity(opacity)
        .onTapGesture {
            if !isCenter {
                haptic.selectionChanged()
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    scrollPosition = CGFloat(index)
                }
                currentIndex = index
                lastHapticIndex = index
                onSelectIndex(index)
            }
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            if isCenter {
                haptic.selectionChanged()
                onLongPressCenter(track)
            }
        }
    }

    @ViewBuilder
    private func coverArtwork(for track: Track, size: CGFloat) -> some View {
        if let image = coverProvider(track) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(Color.black.opacity(0.12), lineWidth: 1)
                )
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color(white: 0.72), Color(white: 0.56)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.30, weight: .light))
                    .foregroundColor(Color(white: 0.25))
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(Color.black.opacity(0.14), lineWidth: 1)
            )
        }
    }
}
