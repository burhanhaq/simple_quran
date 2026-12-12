import StoreKit
import SwiftUI

struct AppRootView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        if let error = environment.persistenceLoadError {
            FriendlyErrorView(message: error).padding()
        } else {
            ZStack { tabs }
                .fullScreenCover(isPresented: Binding(get: { !environment.settings.hasCompletedOnboarding }, set: { _ in })) {
                    OnboardingView()
                }
        }
    }

    private var tabs: some View {
        @Bindable var environment = environment
        return TabView(selection: $environment.selectedTab) {
            Tab(value: AppTab.memorize) { MemorizeView() } label: { tabLabel(.memorize) }
            Tab(value: AppTab.quran) { QuranBrowserView() } label: { tabLabel(.quran) }
        }
        .tint(Color.bronze)
        .tabViewBottomAccessory(isEnabled: environment.miniPlayerSubject != nil) {
            GlobalMiniPlayer()
        }
        // Asked only once the reader or session has closed, so it never interrupts recitation.
        .fullScreenCover(item: $environment.route, onDismiss: askForReviewIfDue) { route in
            SurahScreen(route: route, environment: environment)
        }
    }

    private func askForReviewIfDue() {
        guard environment.reviewPrompt.isDue else { return }
        environment.reviewPrompt.markRequested()
        requestReview()
    }

    private func tabLabel(_ tab: AppTab) -> some View {
        let color = unselectedTabColor(tab)
        return Label {
            Text(tab.title).foregroundStyle(color.map(Color.init(uiColor:)) ?? .primary)
        } icon: {
            if let color, let symbol = UIImage(systemName: tab.systemImage + ".fill") ?? UIImage(systemName: tab.systemImage) {
                Image(uiImage: symbol.withTintColor(color, renderingMode: .alwaysOriginal))
            } else {
                Image(systemName: tab.systemImage)
            }
        }
    }

    /// The glass tab bar ignores UIKit's unselected tint and draws other tabs in plain black in light mode,
    /// so they're pre-colored there. Dark mode keeps the system's light icons.
    private func unselectedTabColor(_ tab: AppTab) -> UIColor? {
        guard colorScheme == .light, environment.selectedTab != tab else { return nil }
        return UIColor(named: "SecondaryText")?.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
    }
}

/// Follows whatever is playing or paused: the user's take once they hear it back, otherwise the
/// reciter. Play and pause lead, the title says whose voice it is, and the rest of the row
/// returns to the screen it came from.
private struct GlobalMiniPlayer: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        Group {
            switch environment.miniPlayerSubject {
            case .take: TakeMiniPlayer(isInline: placement == .inline)
            case .reciter, nil: ReciterMiniPlayer(isInline: placement == .inline)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.appBrownText)
    }
}

/// One row for both voices: play or pause, then what's playing (which opens it), then one more control.
/// Inline, beside a minimized tab bar, only the first two fit.
private struct MiniPlayerRow<Detail: View, Trailing: View>: View {
    @Environment(AppEnvironment.self) private var environment
    let isInline: Bool
    let isPlaying: Bool
    var isLoading = false
    let toggleLabel: String
    let toggle: () -> Void
    let openLabel: String
    let title: String
    @ViewBuilder var detail: () -> Detail
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: isInline ? 8 : 10) {
            Button(action: toggle) {
                ZStack {
                    PlayGlyph(systemName: isPlaying ? "pause.fill" : "play.fill", size: isInline ? 28 : 34)
                        .contentTransition(.symbolEffect(.replace))
                    if isLoading { ProgressView().controlSize(.mini).tint(Color.goldButtonText) }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(toggleLabel)
            .accessibilityIdentifier("playback.toggle")
            Button { environment.reopenPlayer() } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if !isInline { detail().font(.caption).foregroundStyle(Color.secondaryWarm).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(openLabel)
            .accessibilityIdentifier("playback.open")
            if !isInline { trailing() }
        }
        .padding(.leading, isInline ? 4 : 6)
        .padding(.trailing, isInline ? 12 : 8)
    }
}

/// The user's take: whose it is, where it stands, back a few seconds, and a thin line for how far along it is.
private struct TakeMiniPlayer: View {
    @Environment(AppEnvironment.self) private var environment
    let isInline: Bool

    var body: some View {
        let recorder = environment.recorder
        TakeTimeline(recorder: recorder) { position in
            MiniPlayerRow(
                isInline: isInline,
                isPlaying: recorder.take.isPlaying,
                toggleLabel: recorder.take.status.playLabel,
                toggle: { recorder.toggleTake() },
                openLabel: String(localized: "Return to your recitation"),
                title: String(localized: "Your recitation")
            ) {
                Text(TakeTime.summary(recorder.take, position: position, duration: recorder.take.duration,
                                      playingPrefix: recorder.takeTitle))
                    .monospacedDigit()
            } trailing: {
                TakeBackButton(recorder: recorder, identifier: "playback.back")
            }
            .overlay(alignment: .bottom) {
                if !isInline { progressLine(position: position, duration: recorder.take.duration) }
            }
        }
    }

    private func progressLine(position: TimeInterval, duration: TimeInterval) -> some View {
        let fraction = duration > 0 ? min(position / duration, 1) : 0
        return Capsule().fill(Color.warmBorder)
            .frame(height: 2)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(Color.gold).frame(width: proxy.size.width * fraction)
                }
            }
            .padding(.horizontal, 22)
            .accessibilityHidden(true)
    }
}

/// The reciter's passage: which ayah and whose voice, and on to the next ayah.
private struct ReciterMiniPlayer: View {
    @Environment(AppEnvironment.self) private var environment
    let isInline: Bool

    var body: some View {
        let playback = environment.playback
        let snapshot = playback.snapshot
        MiniPlayerRow(
            isInline: isInline,
            isPlaying: snapshot.isPlaying || snapshot.isLoading,
            isLoading: snapshot.isLoading,
            toggleLabel: snapshot.isPlaying || snapshot.isLoading ? String(localized: "Pause") : String(localized: "Play"),
            toggle: { snapshot.isPlaying || snapshot.isLoading ? playback.pause() : playback.resume() },
            openLabel: playback.activeSet == nil ? String(localized: "Return to reader") : String(localized: "Return to session"),
            title: snapshot.setTitle
        ) {
            Text(detail)
        } trailing: {
            Button { playback.skipForward() } label: {
                Image(systemName: "forward.end.fill").font(.body).frame(width: 44, height: 44)
            }
            .foregroundStyle(Color.bronze)
            .accessibilityLabel("Next ayah")
            .accessibilityIdentifier("playback.next")
        }
    }

    private var detail: String {
        let reciter = environment.settings.reciter(in: environment.reciters.catalog).englishName
        guard let ayah = environment.playback.snapshot.currentGlobalAyah,
              let verse = environment.quran.verse(globalAyah: ayah) else { return reciter }
        return String(localized: "\(reciter) · Ayah \(verse.ayahInSurah)")
    }
}
