import DriveCore
import Foundation

/// What the AR overlay and the 3D scene draw: the road users around the car in metres and the
/// ego path, already coloured by risk. Built by the app from the world model and alert state, so
/// the UI module doesn't depend on the risk code.
public struct RoadScene: Sendable, Equatable {
    public struct Object: Sendable, Equatable, Identifiable {
        public var id: Int
        public var cls: ObjectClass
        /// Forward distance from the camera to the object's near face (m).
        public var distance: Double
        /// Lateral position of its centre (m, positive right).
        public var lateral: Double
        public var halfWidth: Double
        /// d(distance)/dt (m/s), negative = getting closer.
        public var rangeRate: Double
        public var ttc: Double?
        public var inPath: Bool
        public var isLead: Bool
        /// Not detected in the latest frame (position predicted).
        public var coasting: Bool
        /// Set when the object is the subject of an alert.
        public var severity: Severity?

        public init(id: Int, cls: ObjectClass, distance: Double, lateral: Double, halfWidth: Double,
                    rangeRate: Double = 0, ttc: Double? = nil, inPath: Bool = false, isLead: Bool = false,
                    coasting: Bool = false, severity: Severity? = nil) {
            self.id = id
            self.cls = cls
            self.distance = distance
            self.lateral = lateral
            self.halfWidth = halfWidth
            self.rangeRate = rangeRate
            self.ttc = ttc
            self.inPath = inPath
            self.isLead = isLead
            self.coasting = coasting
            self.severity = severity
        }
    }

    public var objects: [Object]
    /// Ego path: curvature (1/m, positive right) and half width (m).
    public var pathCurvature: Double
    public var pathHalfWidth: Double
    /// Highest alert severity, for colouring the path.
    public var pathSeverity: Severity?
    /// Ego speed (m/s), nil when unknown.
    public var egoSpeed: Double?
    public var cameraHeight: Double
    public var pitch: Double
    public var roll: Double

    public init(objects: [Object], pathCurvature: Double = 0, pathHalfWidth: Double = 1.15,
                pathSeverity: Severity? = nil, egoSpeed: Double? = nil, cameraHeight: Double, pitch: Double,
                roll: Double = 0) {
        self.objects = objects
        self.pathCurvature = pathCurvature
        self.pathHalfWidth = pathHalfWidth
        self.pathSeverity = pathSeverity
        self.egoSpeed = egoSpeed
        self.cameraHeight = cameraHeight
        self.pitch = pitch
        self.roll = roll
    }

    public var lead: Object? { objects.first(where: \.isLead) }

    /// Lateral position of the path centre at forward distance z.
    public func pathCentre(at z: Double) -> Double { pathCurvature * z * z / 2 }

    /// A sample scene for previews.
    public static let preview = RoadScene(objects: [
        Object(id: 1, cls: .car, distance: 22, lateral: 0.1, halfWidth: 0.9, rangeRate: -4, ttc: 4.1, inPath: true,
               isLead: true, severity: .caution),
        Object(id: 2, cls: .truck, distance: 38, lateral: -3.6, halfWidth: 1.2, rangeRate: 1),
        Object(id: 3, cls: .person, distance: 14, lateral: 4.2, halfWidth: 0.3),
        Object(id: 4, cls: .car, distance: 55, lateral: 0.3, halfWidth: 0.9),
    ], pathCurvature: 0.002, pathSeverity: .caution, egoSpeed: 13.9, cameraHeight: 1.35, pitch: 0.03)
}

extension DriveTheme {
    /// Colour of a road user: by alert severity when it has one, else by class (vulnerable road
    /// users amber, cars teal, large vehicles blue).
    public func color(for o: RoadScene.Object) -> Color {
        if let s = o.severity, s >= .caution { return color(s) }
        return color(for: o.cls)
    }

    public func color(for cls: ObjectClass) -> Color {
        switch cls {
        case .person, .bicycle, .motorcycle, .animal: caution
        case .car: accent
        case .bus, .truck, .train: info
        case .trafficLight, .stopSign: .white
        }
    }
}

import SwiftUI
