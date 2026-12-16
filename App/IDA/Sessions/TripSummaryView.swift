import DriveCore
import DriveUI
import MapKit
import Replay
import Risk
import SwiftUI

/// Builds the trip summary off the main thread: reading a 40-minute session takes a few seconds.
@Observable
@MainActor
final class TripSummaryModel {
    private(set) var trip: TripSummary?
    private(set) var loadError: String?

    func load(_ url: URL) async {
        do {
            trip = try await Task.detached(priority: .userInitiated) {
                TripSummary.build(try RecordedSession(folder: url))
            }.value
        } catch {
            loadError = error.localizedDescription
        }
    }
}

/// A moment to replay: the session and where in its video to start.
struct ReplayRequest: Hashable {
    var session: SessionSummary
    var start: Double
}

/// The parked trip summary (M5, docs/09-ui-ux.md §9.4): the route on a 3D map with the key moments
/// marked, the drive's figures, and the list of moments; each one opens the replay a few seconds
/// before it happened.
///
/// SwiftUI notes:
/// - `.navigationDestination(item:)` pushes a screen when the bound optional is set (here, a
///   `ReplayRequest`) and clears it on the way back.
/// - `ScrollViewReader` lets code scroll a list to a row by its `.id`, used when a map marker is tapped.
struct TripSummaryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.driveTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    var session: SessionSummary
    /// Shown right after a recording, in its own sheet: a Done button instead of the back arrow.
    var onDone: (() -> Void)? = nil

    @State private var model = TripSummaryModel()
    @State private var selected: Int?
    @State private var replay: ReplayRequest?
    @State private var pendingDelete: SessionSummary?
    @State private var camera: MapCameraPosition = .automatic

    /// Seconds of lead-in before a moment, so the replay shows how it came about.
    private static let leadIn = 5.0

    var body: some View {
        ZStack {
            DriveBackdrop()
            if let trip = model.trip {
                GeometryReader { geo in
                    if geo.size.width > geo.size.height {
                        HStack(spacing: DriveMetrics.gutter) {
                            map(trip).frame(maxWidth: .infinity)
                            side(trip, compact: geo.size.height < 520).frame(width: min(420, geo.size.width * 0.44))
                        }
                        .padding(DriveMetrics.gutter)
                    } else {
                        VStack(spacing: DriveMetrics.gutter) {
                            map(trip).frame(height: geo.size.height * 0.45)
                            side(trip, compact: false)
                        }
                        .padding(DriveMetrics.gutter)
                    }
                }
            } else if let error = model.loadError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(theme.critical)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Reading the drive…").font(DriveFont.label(13)).foregroundStyle(theme.textSecondary)
                }
            }
        }
        .navigationTitle(session.meta.created.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .navigationDestination(item: $replay) { SessionReplayView(summary: $0.session, start: $0.start) }
        .confirmDelete($pendingDelete) { s in
            app.delete(s)
            if let onDone { onDone() } else { dismiss() }
        }
        .task {
            await model.load(session.url)
            if let trip = model.trip { camera = Self.overview(trip) }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let onDone {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", action: onDone)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                replay = ReplayRequest(session: session, start: 0)
            } label: {
                Label("Replay", systemImage: "play.fill")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                SessionActions(session: session) { pendingDelete = session }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("Share or delete")
        }
    }

    // MARK: - Map

    @ViewBuilder private func map(_ trip: TripSummary) -> some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        if trip.route.count > 1 {
            Map(position: $camera, selection: $selected) {
                MapPolyline(coordinates: trip.route.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                    .stroke(theme.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                if let a = trip.route.first {
                    Annotation("Start", coordinate: .init(latitude: a.lat, longitude: a.lon)) {
                        endpoint("flag.fill")
                    }
                }
                if let b = trip.route.last {
                    Annotation("End", coordinate: .init(latitude: b.lat, longitude: b.lon)) {
                        endpoint("flag.checkered")
                    }
                }
                ForEach(trip.episodes) { e in
                    if let lat = e.lead.latitude, let lon = e.lead.longitude {
                        Annotation(e.lead.text, coordinate: .init(latitude: lat, longitude: lon)) {
                            marker(e, selected: selected == e.id)
                        }
                        .annotationTitles(.hidden)
                        .tag(e.id)
                    }
                }
            }
            .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
            .clipShape(shape)
            .overlay(shape.stroke(.white.opacity(0.08)))
            .onChange(of: selected) { _, id in
                guard let e = trip.episodes.first(where: { $0.id == id }),
                      let lat = e.lead.latitude, let lon = e.lead.longitude else { return }
                withAnimation(.easeInOut(duration: 0.8)) {
                    camera = .camera(MapCamera(centerCoordinate: .init(latitude: lat, longitude: lon),
                                               distance: 600, heading: 0, pitch: 55))
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "location.slash").font(.system(size: 34, weight: .semibold))
                Text("No GPS route on this drive").font(DriveFont.body())
            }
            .foregroundStyle(theme.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .drivePanel(cornerRadius: 26)
        }
    }

    private func endpoint(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(theme.textOn(.info))
            .padding(7)
            .background(Circle().fill(theme.accent))
            .overlay(Circle().stroke(.white, lineWidth: 1.5))
    }

    private func marker(_ e: TripSummary.Episode, selected: Bool) -> some View {
        let s = DriveModel.severity(e.lead.level)
        return Image(systemName: icon(e.lead))
            .font(.system(size: selected ? 18 : 13, weight: .bold))
            .foregroundStyle(theme.textOn(s))
            .padding(selected ? 10 : 7)
            .background(Circle().fill(theme.color(s)))
            .overlay(Circle().stroke(.white, lineWidth: selected ? 2.5 : 1.5))
            .shadow(color: theme.color(s).opacity(0.7), radius: selected ? 10 : 4)
            .animation(.snappy, value: selected)
    }

    /// The whole route, seen from the south at 45°.
    static func overview(_ trip: TripSummary) -> MapCameraPosition {
        guard trip.route.count > 1 else { return .automatic }
        let lats = trip.route.map(\.lat), lons = trip.route.map(\.lon)
        let (south, north) = (lats.min()!, lats.max()!), (west, east) = (lons.min()!, lons.max()!)
        let centre = CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2)
        let height = (north - south) * 111_000
        let width = (east - west) * 111_000 * cos(centre.latitude * .pi / 180)
        let distance = max(800, max(height, width) * 2.4)
        return .camera(MapCamera(centerCoordinate: centre, distance: distance, heading: 0, pitch: 45))
    }

    // MARK: - Figures and moments

    /// `compact`: a phone in landscape, where height is short: figures in one row, so the list of
    /// moments keeps room for several rows.
    private func side(_ trip: TripSummary, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            if compact {
                HStack(spacing: 8) { figureTiles(trip, size: 19) }
            } else {
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    let tiles = figureList(trip)
                    GridRow { figure(tiles[0], size: 24); figure(tiles[1], size: 24) }
                    GridRow { figure(tiles[2], size: 24); figure(tiles[3], size: 24) }
                }
            }
            levels(trip)
            moments(trip)
        }
    }

    private typealias Figure = (value: String, unit: String?, label: String)

    private func figureList(_ trip: TripSummary) -> [Figure] {
        [(String(format: "%.1f", trip.distance / 1000), "km", "Distance"),
         (DriveFormat.duration(trip.duration), nil, "Time"),
         (trip.averageSpeed.map { "\(Int(($0 * 3.6).rounded()))" } ?? "–", "km/h", "Average"),
         (trip.maxSpeed.map { "\(Int(($0 * 3.6).rounded()))" } ?? "–", "km/h", "Top")]
    }

    @ViewBuilder private func figureTiles(_ trip: TripSummary, size: CGFloat) -> some View {
        ForEach(figureList(trip), id: \.label) { figure($0, size: size) }
    }

    private func figure(_ f: Figure, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(f.value).font(DriveFont.value(size)).foregroundStyle(theme.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let unit = f.unit {
                    Text(unit).font(DriveFont.label(size < 22 ? 10 : 12)).foregroundStyle(theme.textSecondary)
                }
            }
            Text(f.label).font(DriveFont.label(size < 22 ? 11 : 12)).foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, size < 22 ? 10 : 14)
        .padding(.vertical, size < 22 ? 8 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drivePanel(cornerRadius: 18)
    }

    private func levels(_ trip: TripSummary) -> some View {
        let brakes = trip.moments.filter { if case .hardBrake = $0.what { true } else { false } }.count
        // Only what happened: a level with no alerts gets no chip.
        let levels = [AlertLevel.critical, .warning, .caution, .info].filter { trip.count($0) > 0 }
        return ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(levels, id: \.self) { level in
                    StatusChip("\(trip.count(level)) \(DriveModel.severity(level).label)", systemImage: "circle.fill",
                               severity: DriveModel.severity(level))
                }
                if brakes > 0 {
                    StatusChip("\(brakes) hard braking", systemImage: "car.rear.and.tire.marks", severity: .warning)
                }
                if trip.alertSource == .recomputed {
                    StatusChip("Alerts worked out again", systemImage: "arrow.triangle.2.circlepath", severity: .info)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func moments(_ trip: TripSummary) -> some View {
        let episodes = trip.episodes
        return VStack(alignment: .leading, spacing: 8) {
            Text("Key moments").font(DriveFont.label(13)).foregroundStyle(theme.textSecondary)
            if episodes.isEmpty {
                Label("No warnings on this drive", systemImage: "checkmark.shield")
                    .font(DriveFont.body())
                    .foregroundStyle(theme.ok)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .drivePanel(cornerRadius: 18)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(episodes) { e in row(e).id(e.id) }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: selected) { _, id in
                        guard let id else { return }
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
    }

    private func row(_ e: TripSummary.Episode) -> some View {
        let lead = e.lead
        let s = DriveModel.severity(lead.level)
        let isSelected = selected == e.id
        return HStack(spacing: 12) {
            Image(systemName: icon(lead))
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(theme.textOn(s))
                .frame(width: 34, height: 34)
                .background(Circle().fill(theme.color(s)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(lead.text).font(DriveFont.value(16)).foregroundStyle(theme.textPrimary)
                    if e.moments.count > 1 {
                        Text("+\(e.moments.count - 1)").font(DriveFont.label(12)).foregroundStyle(theme.textSecondary)
                    }
                }
                Text(detail(e)).font(DriveFont.label(12)).foregroundStyle(theme.textSecondary)
            }
            Spacer(minLength: 4)
            Button {
                replay = ReplayRequest(session: session, start: max(0, e.videoTime - Self.leadIn))
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.accent)
            .accessibilityLabel("Replay from \(Self.clock(e.videoTime))")
        }
        .padding(.leading, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drivePanel(cornerRadius: 18, tint: isSelected ? theme.color(s) : nil, interactive: true)
        .contentShape(Rectangle())
        .onTapGesture { selected = e.id }
    }

    /// "12:41 · 9 m" or "12:41 · 0.36 g".
    private func detail(_ e: TripSummary.Episode) -> String {
        var parts = [Self.clock(e.videoTime)]
        switch e.lead.what {
        case .hardBrake(let g): parts.append(String(format: "%.2f g", g))
        case .alert(.speeding): if let v = e.lead.value { parts.append("+\(Int(v.rounded())) km/h") }
        case .alert: if let d = e.lead.distance { parts.append("\(Int(d.rounded())) m") }
        }
        return parts.joined(separator: " · ")
    }

    private func icon(_ m: TripSummary.Moment) -> String {
        switch m.what {
        case .alert(let kind): DriveModel.symbol(kind: kind, child: m.child)
        case .hardBrake: "car.rear.and.tire.marks"
        }
    }

    /// Minutes:seconds into the drive.
    static func clock(_ t: Double) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
