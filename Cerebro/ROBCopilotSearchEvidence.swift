import CoreFoundation
import Foundation

/// Reduces a native search report to typed observations for one copilot tool reply.
@objcMembers final class ROBCopilotSearchEvidence: NSObject {
    static func summary(_ report: NSDictionary) -> NSDictionary? {
        guard let version = report["schema_version"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
              version.doubleValue == 1 else { return nil }
        let targets = ["can", "orangeBucket"]
        let statuses = ["searching", "found", "visually_found", "depth_unconfirmed", "not_found",
                        "no_reachable_can", "vision_unavailable", "interrupted", "camera_projection_rejected",
                        "observed_hanging", "hanging_unconfirmed"]
        let status = report["status"] as? String ?? ""
        var output: [String: Any] = ["status": statuses.contains(status) ? status : "unknown"]
        if let observed = report["visually_confirmed"] as? [String] {
            output["visually_confirmed"] = targets.filter(observed.contains)
        }
        if let objects = report["objects"] as? [String: Any] {
            output["localized_targets"] = targets.filter { target in
                guard let object = objects[target] as? [String: Any],
                      let point = object["position"] as? [Double], point.count == 3,
                      point.allSatisfy(\.isFinite) else { return false }
                return true
            }
        }
        for key in ["decoded_observations", "observations_with_depth_samples"] {
            if let n = report[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
               n.doubleValue.isFinite, (0...10_000).contains(n.doubleValue), n.doubleValue == Double(n.intValue) {
                output[key] = n.intValue
            }
        }
        for key in ["depth_required", "collision_registration_verified"] {
            if let value = report[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
                output[key] = value.boolValue
            }
        }
        if let cans = report["confirmed_can_candidates"] as? [[String: Any]] {
            output["confirmed_can_candidate_count"] = cans.prefix(10_000).filter { candidate in
                guard let point = candidate["position"] as? [Double] else { return false }
                return point.count == 3 && point.allSatisfy(\.isFinite)
            }.count
        }
        if let selections = report["nearest_reachable_can_selections"] as? [[String: Any]] {
            let stages = ["targeted_reobservation_1", "targeted_reobservation_2", "centered_grasp_view"]
            output["targeted_reobservation_checks"] = selections.prefix(10_000).filter { selection in
                guard let stage = selection["stage"] as? String else { return false }
                return stages.contains(stage)
            }.count
        }
        let iso = ISO8601DateFormatter()
        if let stamp = report["created_at"] as? String, stamp.utf8.count <= 32, let date = iso.date(from: stamp) {
            output["created_at"] = iso.string(from: date)
        }
        return output as NSDictionary
    }
}
