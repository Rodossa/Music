import SwiftUI
import UIKit

struct CoverFlowView: View {
    let tracks: [Track]
    let resetKey: String
    @Binding var currentIndex: Int
    let coverProvider: (Track) -> UIImage?
    let onSelectIndex: (Int) -> Void
    let onLongPressCenter: (Track) -> Void

    @State private var scrollPosition: CGFloat = 0
    @State private var dragOffset: CGFloat = 0
    @State private var lastHapticSlot: Int = 0

    private let dragStep: CGFloat = 138
    private let haptic = UISelectionFeedbackGenerator()

    private var canLoop: Bool {
        tracks.count >= 2
    }

    private var effectivePosition: CGFloat {
        let raw = scrollPosition - dragOffset / dragStep
        if !canLoop {
            return raw * 0.22
        }
        return raw
    }

    private func normalizedIndex(for slot: Int) -> Int {
        let count = tracks.count
        guard count > 0 else { return 0 }
        return ((slot % count) + count) % count
    }

    private func shortestDelta(from currentSlot: Int, to targetIndex: Int) -> Int {
        let count = tracks.count
        guard count > 1 else { return 0 }
        let currentMod = normalizedIndex(for: currentSlot)
        var delta = targetIndex - currentMod
        if delta > count / 2 { delta -= count }
        if delta < -(count / 2) { delta += count }
        return delta
    }

    var body: some View {
        GeometryReader { geo in
            let coverSize = min(geo.size.width * 0.54, 204)
            let centerSlot = Int(round(effectivePosition))
            let low = canLoop ? (centerSlot - 4) : 0
            let high = canLoop ? (centerSlot + 4) : 0

            ZStack {
                if !tracks.isEmpty {
                    ForEach(low...high, id: \.self) { slot in
                        coverItem(slot: slot, size: coverSize)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        dragOffset = value.translation.width
                        let nearest = canLoop ? Int(round(effectivePosition)) : 0
                        if nearest != lastHapticSlot {
                            haptic.selectionChanged()
                            lastHapticSlot = nearest
                        }
                    }
                    .onEnded { value in
                        guard canLoop else {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
                                dragOffset = 0
                            }
                            return
                        }

                        let predicted = scrollPosition - value.predictedEndTranslation.width / dragStep
                        let current = scrollPosition - value.translation.width / dragStep
                        let blended = (current * 0.55) + (predicted * 0.45)
                        let clampedDelta = max(-4.0, min(4.0, blended - scrollPosition))
                        let targetSlot = Int(round(scrollPosition + clampedDelta))
                        let newRealIndex = normalizedIndex(for: targetSlot)

                        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                            scrollPosition = CGFloat(targetSlot)
                            dragOffset = 0
                        }
                        lastHapticSlot = targetSlot

                        if newRealIndex != currentIndex {
                            currentIndex = newRealIndex
                            onSelectIndex(newRealIndex)
                        }
                    }
            )
        }
        .onAppear {
            haptic.prepare()
            let safe = normalizedIndex(for: currentIndex)
            scrollPosition = CGFloat(safe)
            lastHapticSlot = safe
        }
        .onChange(of: resetKey) { _ in
            let safe = normalizedIndex(for: currentIndex)
            scrollPosition = CGFloat(safe)
            lastHapticSlot = safe
        }
        .onChange(of: tracks.count) { newCount in
            if newCount <= 1 {
                scrollPosition = 0
                lastHapticSlot = 0
            }
        }
        .onChange(of: currentIndex) { newIndex in
            guard !tracks.isEmpty else { return }
            let currentSlot = Int(round(scrollPosition))
            let delta = shortestDelta(from: currentSlot, to: normalizedIndex(for: newIndex))
            guard delta != 0 else { return }
            let targetSlot = currentSlot + delta
            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                scrollPosition = CGFloat(targetSlot)
            }
            lastHapticSlot = targetSlot
        }
    }

    @ViewBuilder
    private func coverItem(slot: Int, size: CGFloat) -> some View {
        let realIndex = normalizedIndex(for: slot)
        let track = tracks[realIndex]
        let d = CGFloat(slot) - effectivePosition
        let absD = abs(d)

        // Зацикленная 3D-перспектива барабана/колеса: обложки плавно загибаются вдаль по кругу
        let theta = max(-2.4, min(2.4, Double(d) * 0.58))
        let radius = Double(size) * 0.80
        let xOffset = CGFloat(sin(theta) * radius + tanh(Double(d) * 1.1) * Double(size) * 0.12)
        let depth = (1.0 - cos(theta)) * 0.5
        let scale = CGFloat(1.0 / (1.0 + depth * 1.65))
        let yOffset = CGFloat(-depth * 24.0) - 2
        let angle = -tanh(Double(d) * 1.05) * 72.0

        let opacity: Double = {
            if absD <= 2.4 { return 1.0 }
            if absD >= 4.0 { return 0.0 }
            let t = Double((absD - 2.4) / 1.6)
            return 1.0 - t * t * (3.0 - 2.0 * t)
        }()

        let isCenter = absD < 0.35

        let shadeOpacity = min(0.26, depth * 0.44)

        VStack(spacing: 0) {
            coverArtwork(for: track, size: size)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.black.opacity(shadeOpacity))
                )
                .shadow(
                    color: Color.black.opacity(isCenter ? 0.28 : 0.14),
                    radius: isCenter ? 13 : 5,
                    x: 0,
                    y: 7
                )

            // Компактное отражение без лишнего пустого зазора под обложкой
            coverArtwork(for: track, size: size)
                .scaleEffect(y: -1)
                .frame(width: size, height: 22, alignment: .top)
                .clipped()
                .opacity(0.22)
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
            perspective: 0.72
        )
        .scaleEffect(scale)
        .offset(x: xOffset, y: yOffset)
        .zIndex(100.0 - Double(absD))
        .opacity(opacity)
        .onTapGesture {
            guard !isCenter, canLoop else { return }
            haptic.selectionChanged()
            let targetIndex = normalizedIndex(for: slot)
            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                scrollPosition = CGFloat(slot)
            }
            lastHapticSlot = slot
            if targetIndex != currentIndex {
                currentIndex = targetIndex
                onSelectIndex(targetIndex)
            }
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            guard isCenter else { return }
            haptic.selectionChanged()
            onLongPressCenter(track)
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
