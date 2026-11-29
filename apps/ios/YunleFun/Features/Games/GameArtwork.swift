import SwiftUI

enum GameCover: String {
    case gomoku
    case flight = "flight-chess"
    case star = "paper-star"
    case watermelon
    case stormCloud = "storm-cloud"
    case pachinko

    init?(_ gameID: String) { self.init(rawValue: gameID) }

    var asset: String {
        switch self {
        case .gomoku: return "GameCoverGomoku"
        case .flight: return "GameCoverFlight"
        case .star: return "GameCoverPaperStar"
        case .watermelon: return "GameCoverWatermelon"
        case .stormCloud: return "GameCoverStormCloud"
        case .pachinko: return "GameCoverPachinko"
        }
    }

    var color: Color {
        switch self {
        case .gomoku: return Color(red: 0.12, green: 0.26, blue: 0.24)
        case .flight: return Color(red: 0.10, green: 0.31, blue: 0.40)
        case .star: return Color(red: 0.18, green: 0.17, blue: 0.34)
        case .watermelon: return Color(red: 0.11, green: 0.33, blue: 0.27)
        case .stormCloud: return Color(red: 0.14, green: 0.19, blue: 0.34)
        case .pachinko: return Color(red: 0.34, green: 0.13, blue: 0.20)
        }
    }

    func header(for game: NativeGame, showsArt: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text(game.name).font(.title3.bold())
                GameMetadataBadges(game: game, tint: .white.opacity(0.9))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .layoutPriority(1)
            Spacer(minLength: 0)
            if showsArt {
                Image(asset).resizable().scaledToFit().frame(maxWidth: 136)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white)
        .background(LinearGradient(colors: [color, color, color.opacity(0.88)], startPoint: .leading, endPoint: .trailing))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct GameMetadataBadges: View {
    let game: NativeGame
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 10) {
            if let players = game.players {
                Label(players.label, systemImage: "person.2")
            }
            if let typeLabel = game.typeLabel {
                Text("·")
                Text(typeLabel)
            }
        }
        .font(.caption)
        .foregroundStyle(tint)
    }
}

struct GameArtworkIcon: View {
    let game: NativeGame
    var size: CGFloat = 48

    private var tintGradient: LinearGradient {
        let base: Color
        if let cover = GameCover(game.gameId) {
            base = cover.color
        } else {
            switch (game.type, game.accent) {
            case (_, "sunset"):
                base = Color(red: 0.62, green: 0.26, blue: 0.22)
            case ("board", _):
                base = Color(red: 0.13, green: 0.31, blue: 0.28)
            case ("party", _):
                base = Color(red: 0.22, green: 0.24, blue: 0.45)
            case ("arcade", _):
                base = Color(red: 0.16, green: 0.33, blue: 0.44)
            default:
                base = Color(red: 0.18, green: 0.29, blue: 0.38)
            }
        }
        return LinearGradient(colors: [base, base.opacity(0.82)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        if game.iconURL != nil {
            ApplicationIcon(application: game.iconApplication, size: size)
        } else if let cover = GameCover(game.gameId) {
            Image(cover.asset)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .background(cover.color)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
                .accessibilityHidden(true)
        } else {
            ZStack {
                tintGradient
                Text(game.displayEmoji)
                    .font(.system(size: size * 0.52))
                    .minimumScaleFactor(0.6)
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            .accessibilityHidden(true)
        }
    }
}

struct GameFeaturedCard: View {
    let game: NativeGame
    var showsArt: Bool = true

    private var surfaceColor: Color {
        if let cover = GameCover(game.gameId) {
            return cover.color
        }
        switch (game.type, game.accent) {
        case (_, "sunset"): return Color(red: 0.42, green: 0.19, blue: 0.18)
        case ("board", _): return Color(red: 0.12, green: 0.26, blue: 0.24)
        case ("party", _): return Color(red: 0.17, green: 0.19, blue: 0.36)
        case ("arcade", _): return Color(red: 0.12, green: 0.28, blue: 0.38)
        default: return Color(red: 0.16, green: 0.25, blue: 0.33)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(game.name)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                GameMetadataBadges(game: game, tint: .white.opacity(0.88))
                if let primary = game.availableModes.first {
                    Text(primary.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.22), in: Capsule())
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showsArt, let cover = GameCover(game.gameId) {
                Image(cover.asset)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 84, height: 64)
                    .accessibilityHidden(true)
            } else {
                GameArtworkIcon(game: game, size: 48)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 232, height: 96, alignment: .leading)
        .background(
            LinearGradient(
                colors: [surfaceColor, surfaceColor.opacity(0.86)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct GameCardHeader: View {
    let game: NativeGame
    let isBrowsing: Bool
    let showsArt: Bool

    private var accentSurfaceColor: Color {
        switch (game.type, game.accent) {
        case (_, "sunset"): return Color(red: 0.42, green: 0.19, blue: 0.18)
        case ("board", _): return Color(red: 0.12, green: 0.26, blue: 0.24)
        case ("party", _): return Color(red: 0.17, green: 0.19, blue: 0.36)
        case ("arcade", _): return Color(red: 0.12, green: 0.28, blue: 0.38)
        default: return Color(red: 0.16, green: 0.25, blue: 0.33)
        }
    }

    var body: some View {
        if isBrowsing, let cover = GameCover(game.gameId) {
            cover.header(for: game, showsArt: showsArt)
        } else if isBrowsing {
            HStack(spacing: 12) {
                GameArtworkIcon(game: game, size: 50)
                VStack(alignment: .leading, spacing: 5) {
                    Text(game.name).font(.headline).foregroundStyle(.white)
                    GameMetadataBadges(game: game, tint: .white.opacity(0.9))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(
                LinearGradient(
                    colors: [accentSurfaceColor, accentSurfaceColor.opacity(0.84)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            HStack(alignment: .top, spacing: 14) {
                GameArtworkIcon(game: game, size: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text(game.name).font(.headline)
                    GameMetadataBadges(game: game)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
