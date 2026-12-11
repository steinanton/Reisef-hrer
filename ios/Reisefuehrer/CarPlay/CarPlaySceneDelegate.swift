import CarPlay
import Combine
import UIKit

/// CarPlay-Oberfläche (Kategorie „Audio“, später „Voice-based conversation“). Nutzt dieselbe Fahrt-Steuerung wie das iPhone.
/// Sichtbar wird sie erst mit der CarPlay-Berechtigung von Apple (auf echten Geräten);
/// im Simulator über Xcode → I/O → External Displays → CarPlay.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interface: CPInterfaceController?
    private var root: CPGridTemplate?
    private var bag = Set<AnyCancellable>()

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        interface = interfaceController
        MainActor.assumeIsolated {
            // Startansicht als Raster mit denselben Feldern wie der Fahrmodus am iPhone.
            // Keine Liste mit Titeln: beim Fahren nichts zum Durchlesen, und nichts vorab verraten.
            let grid = CPGridTemplate(title: title(), gridButtons: buttons())
            grid.tabImage = UIImage(systemName: "car")
            root = grid
            interfaceController.setRootTemplate(grid, animated: false, completion: nil)
            setupNowPlaying()
            // Knöpfe aktuell halten (höchstens alle 2 s).
            TripController.shared.objectWillChange
                .throttle(for: .seconds(2), scheduler: RunLoop.main, latest: true)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let root = self.root else { return }
                        root.updateGridButtons(self.buttons())
                        root.updateTitle(self.title())
                    }
                }
                .store(in: &bag)
        }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didDisconnect interfaceController: CPInterfaceController,
                                  from window: CPWindow) {
        bag.removeAll()
        interface = nil
        root = nil
    }

    // MARK: - Inhalte

    @MainActor private func title() -> String {
        let trip = TripController.shared
        if let t = trip.player.current?.trigger { return t.title }
        return trip.mode == .idle ? "Reiseführer" : "Unterwegs"
    }

    @MainActor private func buttons() -> [CPGridButton] {
        let trip = TripController.shared
        func button(_ title: String, _ symbol: String, _ action: @escaping @MainActor () -> Void) -> CPGridButton {
            CPGridButton(titleVariants: [title], image: UIImage(systemName: symbol) ?? UIImage()) { _ in
                Task { @MainActor in action() }
            }
        }
        let here = button("Was ist hier?", "mappin.and.ellipse") { [weak self] in
            Task { @MainActor in
                await trip.whatIsHere()
                self?.showNowPlaying()
            }
        }
        let askTitle: String
        switch trip.assistant.state {
        case .idle: askTitle = "Frage stellen"
        case .listening: askTitle = "Ich höre zu"
        case .thinking: askTitle = "Einen Moment"
        case .speaking: askTitle = "Antwort läuft"
        }
        let ask = button(askTitle, trip.assistant.state == .listening ? "waveform" : "mic.fill") { trip.assistant.toggle() }
        let pause = button(trip.player.isPaused ? "Weiter" : "Pause",
                           trip.player.isPaused ? "play.fill" : "pause.fill") { trip.player.togglePause() }
        pause.isEnabled = trip.player.current != nil
        let next = button("Nächste", "forward.end.fill") { trip.player.skip() }
        next.isEnabled = trip.player.current != nil
        let more = button("Erzähl mehr", "text.badge.plus") { Task { await trip.assistant.tellMore() } }
        more.isEnabled = trip.player.current != nil || trip.lastStory != nil
        let drive = trip.mode == .idle
            ? button("Fahrt starten", "car.fill") { trip.startDriving() }
            : button("Fahrt beenden", "stop.fill") { trip.stop() }
        return [here, ask, pause, next, more, drive]
    }

    @MainActor private func setupNowPlaying() {
        let np = CPNowPlayingTemplate.shared
        let up = CPNowPlayingImageButton(image: UIImage(systemName: "hand.thumbsup")!) { _ in
            Task { @MainActor in TripController.shared.vote(1) }
        }
        let down = CPNowPlayingImageButton(image: UIImage(systemName: "hand.thumbsdown")!) { _ in
            Task { @MainActor in TripController.shared.vote(-1) }
        }
        let ask = CPNowPlayingImageButton(image: UIImage(systemName: "mic")!) { _ in
            Task { @MainActor in TripController.shared.assistant.toggle() }
        }
        np.updateNowPlayingButtons([down, up, ask])
    }

    @MainActor private func showNowPlaying() {
        guard let interface, interface.topTemplate !== CPNowPlayingTemplate.shared else { return }
        interface.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }
}
