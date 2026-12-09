import DriveUI
import MapKit
import SwiftUI

/// A 3D map that follows the car, heading-up (the road ahead points up, like the camera), with
/// the drive so far as a glowing trail (docs/09-ui-ux.md §9.3 C).
///
/// SwiftUI note: `Map(position:)` is driven by a `MapCameraPosition` state. Setting a new
/// `MapCamera` (centre, distance, heading, pitch) inside `withAnimation` glides the map there, so
/// updating it once per GPS fix (1 Hz) with a 1 s linear animation gives smooth following.
struct DriveMapView: View {
    @Environment(\.driveTheme) private var theme
    var position: CLLocationCoordinate2D?
    /// Direction of travel (degrees from north), when known.
    var heading: Double?
    /// The drive so far.
    var trail: [CLLocationCoordinate2D]
    /// The whole route (replay), drawn faintly under the trail.
    var route: [CLLocationCoordinate2D] = []
    /// Camera distance in metres (closer in the small panel).
    var distance: Double = 500

    @State private var camera: MapCameraPosition = .automatic
    @State private var lastHeading: Double = 0

    var body: some View {
        Map(position: $camera, interactionModes: []) {
            if route.count > 1 {
                MapPolyline(coordinates: route).stroke(.white.opacity(0.35), lineWidth: 4)
            }
            if trail.count > 1 {
                MapPolyline(coordinates: trail)
                    .stroke(LinearGradient(colors: [theme.accent.opacity(0.2), theme.accent], startPoint: .leading,
                                           endPoint: .trailing),
                            style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            }
            if let p = position {
                Annotation("", coordinate: p, anchor: .center) {
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(7)
                        .background(Circle().fill(theme.accent))
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .shadow(color: theme.accent.opacity(0.7), radius: 6)  // heading-up: always points up
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll,
                            showsTraffic: false))
        .mapControlVisibility(.hidden)
        .onAppear { follow(animated: false) }
        .onChange(of: position?.latitude) { follow(animated: true) }
        .onChange(of: heading) { follow(animated: true) }
    }

    private func follow(animated: Bool) {
        guard let p = position else { return }
        // Keep the last heading when stopped (GPS course is undefined at rest).
        if let h = heading { lastHeading = h }
        let cam = MapCamera(centerCoordinate: p, distance: distance, heading: lastHeading, pitch: 60)
        if animated {
            withAnimation(.linear(duration: 1)) { camera = .camera(cam) }
        } else {
            camera = .camera(cam)
        }
    }
}
