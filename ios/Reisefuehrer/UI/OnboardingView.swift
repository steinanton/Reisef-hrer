import SwiftUI

/// Kurze Einführung beim ersten Start, endet mit der Standortfreigabe.
struct OnboardingView: View {
    @EnvironmentObject var trip: TripController
    @State private var page = 0

    private struct Page { let symbol: String; let title: String; let text: String }
    private let pages = [
        Page(symbol: "road.lanes", title: "Die Straße erzählt",
             text: "Während du fährst, erzähle ich dir die Geschichten der Orte, an denen du vorbeikommst. Keine Jahreszahlen-Listen, sondern das, was man sich weitererzählt."),
        Page(symbol: "music.note.house", title: "Läuft einfach nebenher",
             text: "Musik und Navigation werden leiser, solange ich erzähle, und laufen danach normal weiter. Auch mit gesperrtem Bildschirm und in CarPlay."),
        Page(symbol: "mappin.and.ellipse", title: "Was ist hier?",
             text: "Ein Tipp genügt, und ich erzähle sofort, was es in der Nähe gibt. Mit dem Mikrofon kannst du nachfragen, mit Daumen hoch und runter lerne ich, was dir gefällt."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { i in pageView(pages[i]).tag(i) }
                permissionPage.tag(pages.count)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            Button {
                if page < pages.count { withAnimation { page += 1 } } else { finish() }
            } label: {
                Text(page < pages.count ? "Weiter" : "Los geht's")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(.white)
                    .background(Theme.accent.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .padding(.horizontal, 24).padding(.bottom, 12)
            Button("Überspringen") { finish() }
                .font(.subheadline).foregroundStyle(.secondary)
                .padding(.bottom, 20)
                .opacity(page < pages.count ? 1 : 0)
        }
        .background(Theme.paper.ignoresSafeArea())
    }

    private func pageView(_ p: Page) -> some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: p.symbol)
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 150, height: 150)
                .background(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.7), Theme.warm.opacity(0.8)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                .shadow(color: Theme.accent.opacity(0.3), radius: 20, y: 10)
            Text(p.title).font(Theme.title(30)).multilineTextAlignment(.center)
            Text(p.text).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
            Spacer()
        }
    }

    private var permissionPage: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "location.circle.fill")
                .font(.system(size: 90))
                .foregroundStyle(Theme.accent.gradient)
            Text("Dein Standort").font(Theme.title(30))
            Text("Damit ich weiß, woran du vorbeifährst, brauche ich deinen Standort, am besten auch im Hintergrund. Er bleibt auf dem iPhone; zum Server geht nur, wo neue Geschichten gebraucht werden.")
                .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button { trip.requestLocationPermission() } label: {
                Label(permissionLabel, systemImage: "location.fill").font(.headline)
            }
            .buttonStyle(.bordered).controlSize(.large)
            .disabled(trip.location.authorization != .notDetermined)
            Spacer()
            Spacer()
        }
    }

    private var permissionLabel: String {
        switch trip.location.authorization {
        case .notDetermined: "Standort freigeben"
        case .denied, .restricted: "Später in den Einstellungen freigeben"
        default: "Standort freigegeben"
        }
    }

    private func finish() { withAnimation { trip.hasSeenOnboarding = true } }
}
