import Foundation

/// Chance that a pedestrian starts crossing in front of us within 2 s (M4, task 3): a logistic
/// regression trained on PIE (York University, MIT licence; `ml/src/ida_ml/intent.py`, PIE's test
/// sets: AUC 0.77, against 0.72 for sideways speed alone). Its inputs are what the tracker gives:
/// distance, sideways offset, sideways speed towards the middle, closing speed, our speed. People
/// rarely step in front of a fast car, so our speed weighs a lot: someone walking briskly onto a zebra
/// 20 m ahead at 29 km/h scores only 0.31. So no rule uses it yet; it is logged per person
/// (`WorldObject.intent`, `int` in tracks.jsonl) to be checked on later drives.
public enum CrossingIntent {
    /// `ida-intent train` → models/intent/intent.json (16 Dec).
    static let weights = (d: -0.041708820978392694, ax: -0.015004407507237022, inward: 0.2195004845633461,
                          closing: -0.009125516833229326, v: -0.12296916962065729)
    static let bias = 0.8345840450993511

    /// - Parameters: distance (m), lateral offset from the camera (m), inward sideways speed (m/s),
    ///   closing speed (m/s), our speed (m/s).
    public static func probability(distance: Double, lateral: Double, inward: Double, closing: Double,
                                   speed: Double) -> Double {
        let w = weights
        let z = bias + w.d * distance + w.ax * abs(lateral) + w.inward * inward + w.closing * closing + w.v * speed
        return 1 / (1 + exp(-z))
    }

    public static func probability(_ o: WorldObject, speed: Double) -> Double {
        let side: Double = o.lateral >= 0 ? 1 : -1
        return probability(distance: o.distance, lateral: o.lateral, inward: -side * (o.lateralRate ?? 0),
                           closing: -o.rangeRate, speed: speed)
    }
}
