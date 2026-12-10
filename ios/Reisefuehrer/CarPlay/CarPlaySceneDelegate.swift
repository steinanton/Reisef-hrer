import CarPlay
import Combine
import UIKit

/// CarPlay-Oberfläche (Kategorie „Audio“). Nutzt dieselbe Fahrt-Steuerung wie das iPhone.
/// Sichtbar wird sie erst mit der CarPlay-Berechtigung von Apple (auf echten Geräten);
/// im Simulator über Xcode → I/O → External Displays → CarPlay.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interface: CPInterfaceController?
    private var root: CPListTemplate?
    private var bag = Set<AnyCancellable>()

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        interface = interfaceController
        MainActor.assumeIsolated {
            let list = CPListTemplate(title: "Reiseführer", sections: sections())
            list.tabImage = UIImage(systemName: "car")
            root = list
            interfaceController.setRootTemplate(list, animated: false, completion: nil)
            setupNowPlaying()
            // Liste aktuell halten (höchstens alle 2 s).
            TripController.shared.objectWillChange
                .throttle(for: .seconds(2), scheduler: RunLoop.main, latest: true)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated { self?.root?.updateSections(self?.sections() ?? []) }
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

    @MainActor private func sections() -> [CPListSection] {
        let trip = TripController.shared
        let here = CPListItem(text: "Was ist hier?", detailText: "Erzählt sofort eine Geschichte aus der Nähe",
                              image: UIImage(systemName: "mappin.and.ellipse"))
        here.handler = { [weak self] _, done in
            Task { @MainActor in
                await trip.whatIsHere()
                self?.showNowPlaying()
                done()
            }
        }

        let askState = trip.assistant.state
        let ask = CPListItem(text: askState == .listening ? "Ich höre zu … (tippen zum Senden)" : "Frage stellen",
                             detailText: trip.assistant.messages.last(where: { !$0.fromUser })?.text ?? "Rückfrage zur Geschichte",
                             image: UIImage(systemName: "mic"))
        ask.handler = { _, done in
            Task { @MainActor in trip.assistant.toggle(); done() }
        }

        let drive: CPListItem
        if trip.mode == .idle {
            drive = CPListItem(text: "Fahrt starten", detailText: "Geschichten automatisch unterwegs",
                               image: UIImage(systemName: "car.fill"))
            drive.handler = { _, done in Task { @MainActor in trip.startDriving(); done() } }
        } else {
            drive = CPListItem(text: "Fahrt beenden", detailText: trip.statusText, image: UIImage(systemName: "stop.fill"))
            drive.handler = { _, done in Task { @MainActor in trip.stop(); done() } }
        }

        let nearby = trip.upcoming.prefix(12).map { entry -> CPListItem in
            let t = entry.trigger
            let dist = entry.distance.isFinite
                ? (entry.distance < 1000 ? "\(Int(entry.distance)) m" : String(format: "%.0f km", entry.distance / 1000)) : ""
            let item = CPListItem(text: t.title, detailText: [t.placeName, dist].filter { !$0.isEmpty }.joined(separator: " · "))
            item.isPlaying = trip.player.current?.trigger.storyId == t.storyId
            item.handler = { [weak self] _, done in
                Task { @MainActor in
                    await trip.play(t)
                    self?.showNowPlaying()
                    done()
                }
            }
            return item
        }
        return [CPListSection(items: [here, ask, drive]),
                CPListSection(items: Array(nearby), header: "In der Nähe", sectionIndexTitle: nil)]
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
