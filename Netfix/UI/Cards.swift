import SwiftUI

/// Thin bar along the bottom of a thumbnail showing how far a title has been watched.
struct ProgressStrip: View {
    var fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.28))
                Rectangle().fill(Theme.accent).frame(width: geo.size.width * min(max(fraction, 0.02), 1))
            }
        }
        .frame(height: 4)
    }
}

/// Stand-in artwork for titles that have no poster yet.
struct ArtworkPlaceholder: View {
    var name: String
    var large = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.2), Color(white: 0.11)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 10) {
                Image(systemName: "film")
                    .font(.system(size: large ? 34 : 24, weight: .light))
                    .foregroundStyle(Theme.tertiaryText)
                Text(name)
                    .font(.system(size: large ? 16 : 13, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(12)
        }
    }
}

private struct CardMenu: ViewModifier {
    let title: Title
    let state: TitleState
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav

    func body(content: Content) -> some View {
        content.contextMenu {
            Button(state.inProgress ? "Resume" : "Play") { nav.play(title, library: library) }
            Button("Show Details") { nav.open(title) }
            Divider()
            if state.watched {
                Button("Mark as Unwatched") { library.setWatched(false, title: title) }
            } else {
                Button("Mark as Watched") { library.setWatched(true, title: title) }
            }
            if state.inProgress {
                Button("Remove from Continue Watching") { library.clearProgress(title: title) }
            }
        }
    }
}

/// Portrait poster card used in most rows and in the grids.
struct PosterCard: View {
    let title: Title
    var width: CGFloat = 164
    var dimmed = false

    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav
    @State private var hovering = false

    var body: some View {
        let state = library.state(of: title)
        Button { nav.open(title) } label: {
            VStack(alignment: .leading, spacing: 8) {
                RemoteImage(url: TMDBClient.imageURL(title.posterPath, size: "w342")) {
                    ArtworkPlaceholder(name: title.name)
                }
                .frame(width: width, height: width * 1.5)
                .clipped()
                .overlay(alignment: .bottom) {
                    if let fraction = state.fraction { ProgressStrip(fraction: fraction) }
                }
                .overlay(alignment: .topTrailing) {
                    if state.watched && !state.inProgress {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Theme.accent)
                            .padding(7)
                    }
                }
                .overlay {
                    if hovering {
                        ZStack {
                            Color.black.opacity(0.35)
                            Button { nav.play(title, library: library) } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 20, weight: .bold))
                                    .frame(width: 52, height: 52)
                                    .foregroundStyle(.black)
                                    .background(.white, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help(state.inProgress ? "Resume" : "Play")
                        }
                        .transition(.opacity)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(hovering ? 0.85 : 0.08), lineWidth: hovering ? 2 : 1)
                }
                .opacity(dimmed && !hovering ? 0.62 : 1)
                .shadow(color: .black.opacity(hovering ? 0.6 : 0), radius: 14, y: 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle(state))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverLift(hovering)
        .onHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        .modifier(CardMenu(title: title, state: state))
        .zIndex(hovering ? 1 : 0)
    }

    private func subtitle(_ state: TitleState) -> String {
        if let left = state.remainingMinutes, title.kind == .movie { return "\(Format.duration(minutes: left)) left" }
        if title.kind == .show {
            let count = state.totalEpisodes
            if state.watchedEpisodes > 0 && !state.watched { return "\(state.watchedEpisodes) of \(count) episodes" }
            return count == 1 ? "1 episode" : "\(count) episodes"
        }
        return title.year.map(String.init) ?? " "
    }
}

/// Wide card for Continue Watching: backdrop, progress bar and time left.
struct LandscapeCard: View {
    let title: Title
    var width: CGFloat = 320

    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var nav
    @State private var hovering = false

    var body: some View {
        let state = library.state(of: title)
        Button { nav.play(title, library: library) } label: {
            VStack(alignment: .leading, spacing: 8) {
                RemoteImage(url: TMDBClient.imageURL(title.backdropPath ?? title.posterPath, size: "w780")) {
                    ArtworkPlaceholder(name: title.name, large: true)
                }
                .frame(width: width, height: width * 9 / 16)
                .clipped()
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(title.name)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 14)
                }
                .overlay {
                    Image(systemName: "play.fill")
                        .font(.system(size: 22, weight: .bold))
                        .frame(width: 58, height: 58)
                        .foregroundStyle(.black)
                        .background(.white, in: Circle())
                        .opacity(hovering ? 1 : 0)
                }
                .overlay(alignment: .bottom) {
                    ProgressStrip(fraction: state.fraction ?? 0)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(hovering ? 0.85 : 0.08), lineWidth: hovering ? 2 : 1)
                }
                .shadow(color: .black.opacity(hovering ? 0.6 : 0), radius: 14, y: 8)

                HStack(spacing: 6) {
                    Text(detail(state))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button { nav.open(title) } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .help("Details")
                }
                .frame(width: width)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverLift(hovering, scale: 1.03)
        .onHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering = inside } }
        .modifier(CardMenu(title: title, state: state))
        .zIndex(hovering ? 1 : 0)
    }

    private func detail(_ state: TitleState) -> String {
        var parts: [String] = []
        if title.kind == .show, let file = state.resumeFile, let s = file.parsed.season, let e = file.parsed.episode {
            parts.append("S\(s) · E\(e)")
        }
        if let left = state.remainingMinutes {
            parts.append("\(Format.duration(minutes: left)) left")
        } else if title.kind == .show {
            parts.append("Next episode")
        }
        return parts.joined(separator: "  ·  ")
    }
}

/// One horizontally scrolling shelf on the home screen.
struct ShelfRow: View {
    let row: HomeRow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(row.name)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                Text("\(row.titles.count)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.tertiaryText)
            }
            .padding(.horizontal, Theme.sidePadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(row.titles) { title in
                        switch row.style {
                        case .landscape: LandscapeCard(title: title)
                        case .poster: PosterCard(title: title)
                        case .watched: PosterCard(title: title, dimmed: true)
                        }
                    }
                }
                .padding(.horizontal, Theme.sidePadding)
                .padding(.vertical, 10)
            }
        }
    }
}
