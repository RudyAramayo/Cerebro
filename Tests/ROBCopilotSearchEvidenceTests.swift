import Foundation

@main
enum ROBCopilotSearchEvidenceTests {
    static func main() throws {
        let privateText = "/fixture/private/search-recording"
        let position = [0.12, 0.33, 0.76]
        let source: NSDictionary = [
            "schema_version": 1, "status": "visually_found", "created_at": "2026-11-30T18:15:03Z",
            "visually_confirmed": ["can", privateText, "orangeBucket", "can"],
            "objects": ["can": ["position": position], "orangeBucket": ["position": [Double.nan, 0, 1]]],
            "confirmed_can_candidates": [["position": position, "recording": privateText], ["detail": privateText]],
            "nearest_reachable_can_selections": [["stage": "before_targeted_reobservation"],
                ["stage": "targeted_reobservation_1"], ["stage": "centered_grasp_view"],
                ["stage": "targeted_reobservation_" + privateText]],
            "decoded_observations": 6, "observations_with_depth_samples": 4,
            "depth_required": true, "collision_registration_verified": false,
            "views": [["image": privateText]], "recording": privateText, "detail": privateText
        ]
        let summary = ROBCopilotSearchEvidence.summary(source)!
        let expected: NSDictionary = [
            "status": "visually_found", "created_at": "2026-11-30T18:15:03Z",
            "visually_confirmed": ["can", "orangeBucket"], "localized_targets": ["can"],
            "confirmed_can_candidate_count": 1, "targeted_reobservation_checks": 2,
            "decoded_observations": 6, "observations_with_depth_samples": 4,
            "depth_required": true, "collision_registration_verified": false
        ]
        precondition(summary == expected)
        precondition(JSONSerialization.isValidJSONObject(summary))
        let serialized = String(decoding: try JSONSerialization.data(withJSONObject: summary), as: UTF8.self)
        precondition(!serialized.contains(privateText))
        for invalidVersion in [true as Any, 1.25, "1", 2] {
            precondition(ROBCopilotSearchEvidence.summary(["schema_version": invalidVersion]) == nil)
        }
        let malformed: NSDictionary = ["schema_version": 1, "status": privateText, "created_at": privateText,
            "decoded_observations": 1.2, "observations_with_depth_samples": true,
            "depth_required": "true", "collision_registration_verified": 1]
        precondition(ROBCopilotSearchEvidence.summary(malformed) == ["status": "unknown"])
        let historical: NSDictionary = ["schema_version": 1, "status": "interrupted", "decoded_observations": 0]
        precondition(ROBCopilotSearchEvidence.summary(historical) == ["status": "interrupted", "decoded_observations": 0])
        print("Copilot native search receipts preserve bounded factual observations and exclude private records.")
    }
}
