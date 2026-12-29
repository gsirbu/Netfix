import SwiftUI
import AppKit
import Observation

enum Theme {
    static let background = Color(red: 0.039, green: 0.043, blue: 0.059)
    static let surface = Color.white.opacity(0.07)
    static let surfaceStrong = Color.white.opacity(0.12)
    static let accent = Color(red: 0.96, green: 0.36, blue: 0.20)
    static let secondaryText = Color.white.opacity(0.62)
    static let tertiaryText = Color.white.opacity(0.4)
    static let sidePadding: CGFloat = 48
    /// Room above the top bar for the window's close, minimise and zoom buttons.
    static let topBarInset: CGFloat = 18
}

enum MainTab: String, CaseIterable, Identifiable {
    case home = "Home"
    case movies = "Movies"
    case series = "Series"
    var id: String { rawValue }
}

/// What the player was asked to play: one film, or a run of episodes.
struct PlayerSession: Identifiable {
    let id = UUID()
    var titleID: String
    var queue: [MediaFile]
    var index: Int
    var startOver: Bool
}

/// Window-level navigation: which tab, which detail page, and whether the player is up.
@MainActor
@Observable
final class Navigator {
    var tab: MainTab = .home
    var detailStack: [String] = []
    var player: PlayerSession?
    var searchText = ""

    func open(_ title: Title) {
        if detailStack.last != title.id { detailStack.append(title.id) }
    }

    func back() {
        if !detailStack.isEmpty { detailStack.removeLast() }
    }

    /// Plays a title from where it was left: the film itself, or the next episode with the rest queued after it.
    func play(_ title: Title, library: Library, file: MediaFile? = nil, startOver: Bool = false) {
        let all = library.files(of: title)
        guard !all.isEmpty else { return }
        let target = file ?? library.state(of: title).resumeFile ?? all[0]
        if title.kind == .show {
            let index = all.firstIndex { $0.key == target.key } ?? 0
            player = PlayerSession(titleID: title.id, queue: all, index: index, startOver: startOver)
        } else {
            player = PlayerSession(titleID: title.id, queue: [target], index: 0, startOver: startOver)
        }
    }
}

extension View {
    /// Scale and highlight on hover, the way streaming apps lift a card under the pointer.
    func hoverLift(_ hovering: Bool, scale: CGFloat = 1.045) -> some View {
        scaleEffect(hovering ? scale : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.8), value: hovering)
    }
}

struct PillButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 18)
            .frame(height: 38)
            .foregroundStyle(prominent ? Color.black : Color.white)
            .background(prominent ? Color.white : Theme.surfaceStrong, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 38

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .frame(width: size, height: size)
            .foregroundStyle(.white)
            .background(Theme.surfaceStrong, in: Circle())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Circle())
    }
}

/// Keeps a flag in step with whether the window is full screen, so layouts can drop the space
/// they leave for the traffic lights.
private struct FullScreenTracker: ViewModifier {
    @Binding var isFullScreen: Bool

    func body(content: Content) -> some View {
        content
            .onAppear {
                isFullScreen = (NSApp.keyWindow ?? NSApp.mainWindow)?.styleMask.contains(.fullScreen) ?? false
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in
                isFullScreen = true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
                isFullScreen = false
            }
    }
}

extension View {
    func trackFullScreen(_ flag: Binding<Bool>) -> some View {
        modifier(FullScreenTracker(isFullScreen: flag))
    }
}
