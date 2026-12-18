import Foundation

enum Fmt {
    static func num(_ v: Double?, _ digits: Int = 1, _ unit: String = "") -> String {
        guard let v, v.isFinite else { return "–" }
        // Avoid "-0" for small negative readings that round to zero.
        let scale = pow(10, Double(digits))
        let shown = (v * scale).rounded() == 0 ? 0 : v
        let s = String(format: "%.\(digits)f", shown)
        return unit.isEmpty ? s : "\(s) \(unit)"
    }

    static func duration(_ seconds: Double?) -> String {
        guard let s = seconds, s > 0, s.isFinite else { return "–" }
        let total = Int(s)
        let d = total / 86400, h = (total % 86400) / 3600, m = (total % 3600) / 60
        if d > 0 { return "\(d) d \(h) h" }
        return h > 0 ? "\(h) h \(m) m" : "\(m) m"
    }

    static func trend(_ t: Double?) -> String {
        guard let t else { return "" }
        let arrow = t > 1 ? "↑↑" : t > 0.2 ? "↑" : t < -1 ? "↓↓" : t < -0.2 ? "↓" : "→"
        return "\(arrow) \(String(format: "%+.2f", t)) mbar/h"
    }
}
