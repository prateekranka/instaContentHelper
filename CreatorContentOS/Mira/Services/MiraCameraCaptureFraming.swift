import CoreGraphics
import CoreMotion
import CoreVideo
import Observation
import Vision

@MainActor @Observable
final class MiraCameraTiltMonitor {
    private(set) var currentPitchDegrees: Double?
    private(set) var isAvailable = false

    @ObservationIgnored private let motion = CMMotionManager()
    private var running = false

    func start() {
        guard !running else { return }
        isAvailable = motion.isDeviceMotionAvailable
        guard isAvailable else { return }
        running = true
        motion.deviceMotionUpdateInterval = 1.0 / 15.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let gravity = data?.gravity else { return }
            // Portrait upright: gravity.y ~ -1, gravity.z ~ 0 -> 0 deg (eye-level)
            // Flat-lay overhead pointing down: gravity.z ~ -1, gravity.y ~ 0 -> 90 deg
            let radians = atan2(-gravity.z, -gravity.y)
            let degrees = radians * 180.0 / .pi
            self.currentPitchDegrees = min(max(-90, degrees), 90)
        }
    }

    func stop() {
        guard running else { return }
        running = false
        motion.stopDeviceMotionUpdates()
        currentPitchDegrees = nil
    }

    func isAligned(to targetDegrees: Double, tolerance: Double = 8) -> Bool {
        guard let currentPitchDegrees else { return false }
        return abs(currentPitchDegrees - targetDegrees) <= tolerance
    }

    func guidanceTip(for targetDegrees: Double, tolerance: Double = 8) -> String? {
        guard let currentPitchDegrees else { return nil }
        let delta = targetDegrees - currentPitchDegrees
        if abs(delta) <= tolerance { return "Angle locked" }
        return delta > 0 ? "Tilt phone down" : "Tilt phone up"
    }
}

enum MiraCameraCue: Equatable, Sendable {
    case findFrame
    case stepBack
    case comeCloser
    case liftPhone
    case lowerPhone
    case moveLeft
    case moveRight
    case turnSide
    case ready

    var tip: String {
        switch self {
        case .findFrame: "Move into the frame."
        case .stepBack: "Step back one step."
        case .comeCloser: "Come a little closer."
        case .liftPhone: "Lift the phone a little."
        case .lowerPhone: "Lower the phone a little."
        case .moveLeft: "Move a little left."
        case .moveRight: "Move a little right."
        case .turnSide: "Turn a little to the side."
        case .ready: "Perfect. Hold it."
        }
    }
}

enum MiraCameraGuide {
    static func normalizedRect(for framing: MiraFrameType) -> CGRect {
        switch framing {
        case .face: CGRect(x: 0.18, y: 0.16, width: 0.64, height: 0.51)
        case .headShoulders: CGRect(x: 0.10, y: 0.13, width: 0.80, height: 0.57)
        case .halfBody: CGRect(x: 0.10, y: 0.12, width: 0.80, height: 0.67)
        case .fullBody: CGRect(x: 0.10, y: 0.10, width: 0.80, height: 0.78)
        case .side: CGRect(x: 0.20, y: 0.12, width: 0.60, height: 0.69)
        case .closeUp: CGRect(x: 0.15, y: 0.27, width: 0.70, height: 0.48)
        }
    }
}

struct MiraCameraLandmarks: Codable, Sendable {
    let face: CGRect?
    let yaw: Double?
    let hasPose: Bool
    let nose: CGPoint?
    let shoulders: [CGPoint]
    let hips: [CGPoint]
    let ankles: [CGPoint]
    let wrists: [CGPoint]
}

struct MiraCameraFrameReport: Equatable, Sendable {
    let cue: MiraCameraCue?
    let alignedGuideIDs: Set<UUID>

    static let empty = MiraCameraFrameReport(cue: nil, alignedGuideIDs: [])
}

final class MiraCameraFramingAnalysis {
    private let framing: MiraFrameType
    private let guides: [MiraFramingGuide]
    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let bodyRequest = VNDetectHumanBodyPoseRequest()
    private let saliencyRequest = VNGenerateAttentionBasedSaliencyImageRequest()
    var previewSize: CGSize = .zero

    init(framing: MiraFrameType, guides: [MiraFramingGuide] = []) {
        self.framing = framing
        self.guides = guides
    }

    func cue(for buffer: CVPixelBuffer) -> MiraCameraCue? {
        report(for: buffer).cue
    }

    func report(for buffer: CVPixelBuffer) -> MiraCameraFrameReport {
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up)
        guard previewSize.width > 0, previewSize.height > 0 else { return .empty }
        let landmarks = try? detectLandmarks(in: handler)
        let salientBoxes = detectSalientRegions(in: handler)
        return report(for: landmarks, imageSize: size, salientBoxes: salientBoxes)
    }

    func detectLandmarks(in handler: VNImageRequestHandler) throws -> MiraCameraLandmarks {
        let needsPose = framing != .face
        try handler.perform(needsPose ? [faceRequest, bodyRequest] : [faceRequest])
        let face = faceRequest.results?.max { $0.boundingBox.width < $1.boundingBox.width }
        let box = face?.boundingBox
        let pose = needsPose ? bodyRequest.results?.max {
            association($0, face: box) < association($1, face: box)
        } : nil
        let nose = pose.flatMap { try? $0.recognizedPoint(.nose) }
        return MiraCameraLandmarks(
            face: box, yaw: face?.yaw?.doubleValue, hasPose: pose != nil,
            nose: nose.flatMap { $0.confidence >= 0.25 ? $0.location : nil },
            shoulders: points(in: pose, joints: [.leftShoulder, .rightShoulder]),
            hips: points(in: pose, joints: [.leftHip, .rightHip]),
            ankles: points(in: pose, joints: [.leftAnkle, .rightAnkle]),
            wrists: points(in: pose, joints: [.leftWrist, .rightWrist])
        )
    }

    private func detectSalientRegions(in handler: VNImageRequestHandler) -> [CGRect] {
        guard guides.contains(where: { $0.kind == .prop }) else { return [] }
        do {
            try handler.perform([saliencyRequest])
            return saliencyRequest.results?.first?.salientObjects?.map(\.boundingBox) ?? []
        } catch {
            return []
        }
    }

    func cue(for landmarks: MiraCameraLandmarks, imageSize: CGSize) -> MiraCameraCue? {
        report(for: landmarks, imageSize: imageSize).cue
    }

    func report(
        for landmarks: MiraCameraLandmarks?, imageSize: CGSize, salientBoxes: [CGRect] = []
    ) -> MiraCameraFrameReport {
        guard previewSize.width > 0, previewSize.height > 0 else { return .empty }
        let scale = max(previewSize.width / imageSize.width, previewSize.height / imageSize.height)
        let fill = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let width = fill.width / previewSize.width
        let height = fill.height / previewSize.height

        func displayed(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - 0.5) * width + 0.5, y: (0.5 - point.y) * height + 0.5)
        }

        func displayedRect(_ visionRect: CGRect) -> CGRect {
            let topLeft = displayed(CGPoint(x: visionRect.minX, y: visionRect.maxY))
            return CGRect(x: topLeft.x, y: topLeft.y, width: visionRect.width * width, height: visionRect.height * height)
        }

        var subjectBounds = CGRect.null
        var displayedWrists: [CGPoint] = []
        var computedCue: MiraCameraCue?

        if let landmarks {
            displayedWrists = landmarks.wrists.map(displayed)
            if let box = landmarks.face {
                subjectBounds = displayedRect(box)
            }
            if framing != .closeUp {
                computedCue = evaluateCue(
                    landmarks: landmarks, displayed: displayed, bounds: &subjectBounds
                )
            } else {
                for point in landmarks.shoulders.map(displayed) + displayedWrists {
                    subjectBounds = subjectBounds.union(CGRect(x: point.x - 0.03, y: point.y - 0.03, width: 0.06, height: 0.06))
                }
            }
        }

        let displayedSalient = salientBoxes.map(displayedRect)
        let aligned = evaluateAlignedGuides(
            cue: computedCue,
            subjectBounds: subjectBounds,
            wrists: displayedWrists,
            salientRects: displayedSalient
        )
        return MiraCameraFrameReport(cue: computedCue, alignedGuideIDs: aligned)
    }

    private func evaluateCue(
        landmarks: MiraCameraLandmarks,
        displayed: (CGPoint) -> CGPoint,
        bounds: inout CGRect
    ) -> MiraCameraCue {
        if framing == .face {
            guard landmarks.face != nil else { return .findFrame }
            return compare(bounds, minimumHeight: 0.13)
        }
        guard landmarks.hasPose else { return landmarks.face != nil ? .stepBack : .findFrame }

        let shoulders = landmarks.shoulders.map(displayed)
        guard shoulders.count == 2 || (framing == .side && !shoulders.isEmpty) else { return .stepBack }

        if bounds.isNull {
            guard let nose = landmarks.nose else { return .findFrame }
            let center = displayed(nose)
            let shoulderY = shoulders.map(\.y).min() ?? center.y
            let headHeight = max(0.035, (shoulderY - center.y) * 2.0)
            bounds = CGRect(x: center.x - headHeight * 0.35, y: center.y - headHeight * 0.64,
                            width: headHeight * 0.7, height: headHeight)
        }
        var bodyPoints = shoulders
        if framing == .fullBody || framing == .halfBody || framing == .side {
            let hips = landmarks.hips.map(displayed)
            guard hips.count == 2 || (framing == .side && !hips.isEmpty) else { return .stepBack }
            bodyPoints += hips
        }
        if framing == .fullBody {
            let ankles = landmarks.ankles.map(displayed)
            guard ankles.count == 2 else { return .stepBack }
            bodyPoints += ankles.map { CGPoint(x: $0.x, y: $0.y + 0.035) }
            bodyPoints += landmarks.wrists.map(displayed)
        }
        for point in bodyPoints {
            let x = min(point.x, bounds.minX)
            let y = min(point.y, bounds.minY)
            bounds = CGRect(x: x, y: y, width: max(point.x, bounds.maxX) - x, height: max(point.y, bounds.maxY) - y)
        }

        let minimumHeight: CGFloat
        switch framing {
        case .fullBody: minimumHeight = 0.39
        case .halfBody, .side: minimumHeight = 0.24
        default: minimumHeight = 0.13
        }
        let cue = compare(bounds, minimumHeight: minimumHeight)
        if cue == .ready, framing == .side, let yaw = landmarks.yaw, abs(yaw) < 0.38 {
            return .turnSide
        }
        return cue
    }

    private func evaluateAlignedGuides(
        cue: MiraCameraCue?,
        subjectBounds: CGRect,
        wrists: [CGPoint],
        salientRects: [CGRect]
    ) -> Set<UUID> {
        guard !guides.isEmpty else { return [] }
        var aligned: Set<UUID> = []
        for guide in guides {
            let target = guide.normalizedRect
            switch guide.kind {
            case .subject:
                if cue == .ready || overlaps(subjectBounds, target: target, minCoverage: 0.22) {
                    aligned.insert(guide.id)
                }
            case .prop:
                let expanded = target.insetBy(dx: -0.04, dy: -0.04)
                let wristHit = wrists.contains { expanded.contains($0) }
                let salientHit = salientRects.contains { overlaps($0, target: target, minCoverage: 0.18) }
                let subjectOverlap = !subjectBounds.isNull && overlaps(subjectBounds, target: target, minCoverage: 0.18)
                if wristHit || salientHit || subjectOverlap {
                    aligned.insert(guide.id)
                }
            case .horizon:
                if cue == .ready {
                    aligned.insert(guide.id)
                }
            }
        }
        return aligned
    }

    private func overlaps(_ candidate: CGRect, target: CGRect, minCoverage: CGFloat) -> Bool {
        guard !candidate.isNull, !candidate.isEmpty, !target.isEmpty else { return false }
        let intersection = candidate.intersection(target)
        guard !intersection.isNull else { return false }
        let coverage = (intersection.width * intersection.height) / (target.width * target.height)
        return coverage >= minCoverage || target.contains(CGPoint(x: candidate.midX, y: candidate.midY))
    }

    private func association(_ pose: VNHumanBodyPoseObservation, face: CGRect?) -> Float {
        guard let face, let nose = try? pose.recognizedPoint(.nose) else { return pose.confidence }
        let distance = hypot(nose.location.x - face.midX, nose.location.y - face.midY)
        return nose.confidence - Float(distance) * 3
    }

    private func points(
        in pose: VNHumanBodyPoseObservation?, joints: [VNHumanBodyPoseObservation.JointName]
    ) -> [CGPoint] {
        guard let pose else { return [] }
        return joints.compactMap { joint in
            guard let point = try? pose.recognizedPoint(joint), point.confidence >= 0.24 else { return nil }
            return point.location
        }
    }

    private func compare(_ bounds: CGRect, minimumHeight: CGFloat) -> MiraCameraCue {
        let guide = MiraCameraGuide.normalizedRect(for: framing).insetBy(dx: -0.015, dy: -0.015)
        if bounds.width > guide.width || bounds.height > guide.height { return .stepBack }
        if bounds.minX < guide.minX { return .moveRight }
        if bounds.maxX > guide.maxX { return .moveLeft }
        if bounds.minY < guide.minY { return .liftPhone }
        if bounds.maxY > guide.maxY { return .lowerPhone }
        if bounds.height < minimumHeight { return .comeCloser }
        return .ready
    }
}
