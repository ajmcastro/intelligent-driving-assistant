import CoreLocation
import DriveCore
import DriveUI
import Link
import Observation
import UIKit

/// The iPad's end of the link (M5): finds the iPhone, keeps reconnecting, and holds what the
/// display draws. Nothing here runs a model; the phone does all the work.
@Observable
@MainActor
final class DisplayModel {
    enum Connection: Equatable {
        case searching
        case connecting(String)
        case connected(LinkHello)
        case lost(String?)
    }

    struct RecentAlert: Identifiable, Equatable {
        var alert: AlertPresentation
        var at: Date
        var id: Int { alert.id }
    }

    private(set) var connection: Connection = .searching
    private(set) var state: LinkState?
    /// When the last state arrived (to tell a parked phone from a live one).
    private(set) var lastStateAt: Date?
    /// Camera frame → arrival here (s): median and worst of the last ~2 s.
    private(set) var delay: (median: Double, worst: Double)?
    private(set) var roundTrip: Double?
    /// Newest first.
    private(set) var recentAlerts: [RecentAlert] = []
    private(set) var trail: [CLLocationCoordinate2D] = []
    /// Times the link dropped since this screen opened, and how long the last outage lasted.
    private(set) var drops = 0
    private(set) var lastOutage: Double?

    private var client: LinkClient?
    private var ages: [Double] = []
    private var droppedAt: Date?

    func start() {
        guard client == nil else { return }
        let c = LinkClient(hello: LinkHello(role: .display, device: UIDevice.current.name,
                                            appVersion: DeviceInfo.appVersion))
        client = c
        c.start()
        Task { [weak self] in
            for await e in c.events {
                guard let self else { return }
                self.handle(e)
            }
        }
    }

    func stop() {
        client?.stop()
        client = nil
    }

    private func handle(_ e: LinkClient.Event) {
        switch e {
        case .searching:
            if case .connected = connection { return }
            if case .lost = connection { return }
            connection = .searching
        case .connecting(let name):
            if case .lost = connection { return }
            connection = .connecting(name)
        case .connected(let hello):
            connection = .connected(hello)
            if let droppedAt { lastOutage = Date().timeIntervalSince(droppedAt) }
            droppedAt = nil
        case .state(let s, let age):
            receive(s, age: age)
        case .roundTrip(let rtt):
            roundTrip = rtt
        case .disconnected(let reason):
            if case .connected = connection {
                drops += 1
                droppedAt = Date()
            }
            connection = .lost(reason)
            delay = nil
            ages.removeAll()
        }
    }

    private func receive(_ s: LinkState, age: Double?) {
        if let old = state, s.status.carId != old.status.carId { trail.removeAll() }
        state = s
        lastStateAt = Date()
        if let age {
            ages.append(age)
            if ages.count > 40 { ages.removeFirst(ages.count - 40) }
            let sorted = ages.sorted()
            delay = (sorted[sorted.count / 2], sorted.last!)
        }
        if let a = s.alert, recentAlerts.first?.id != a.id {
            recentAlerts.insert(RecentAlert(alert: a, at: Date()), at: 0)
            if recentAlerts.count > 8 { recentAlerts.removeLast() }
        } else if let a = s.alert, let i = recentAlerts.firstIndex(where: { $0.id == a.id }),
                  a.severity > recentAlerts[i].alert.severity {
            recentAlerts[i].alert = a  // escalated
        }
        if let lat = s.status.latitude, let lon = s.status.longitude {
            let p = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            if let last = trail.last {
                let moved = CLLocation(latitude: last.latitude, longitude: last.longitude)
                    .distance(from: CLLocation(latitude: lat, longitude: lon))
                if moved > 5 { trail.append(p) }
                if moved > 2_000 { trail = [p] }  // replay jumped to another drive
            } else {
                trail.append(p)
            }
            if trail.count > 3_000 { trail.removeFirst(trail.count - 3_000) }
        }
    }
}
