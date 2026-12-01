import CoreGraphics
import CoreVideo
import Vision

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

final class MiraCameraFramingAnalysis {
    private let framing: MiraFrameType
    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let bodyRequest = VNDetectHumanBodyPoseRequest()
    var previewSize: CGSize = .zero

    init(framing: MiraFrameType) {
        self.framing = framing
    }

    func cue(for buffer: CVPixelBuffer) -> MiraCameraCue? {
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up)
        guard framing != .closeUp, previewSize.width > 0, previewSize.height > 0,
            let landmarks = try? detectLandmarks(in: handler) else { return nil }
        return cue(for: landmarks, imageSize: size)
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

    func cue(for landmarks: MiraCameraLandmarks, imageSize: CGSize) -> MiraCameraCue? {
        guard framing != .closeUp, previewSize.width > 0, previewSize.height > 0 else { return nil }

        let scale = max(previewSize.width / imageSize.width, previewSize.height / imageSize.height)
        let fill = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let width = fill.width / previewSize.width
        let height = fill.height / previewSize.height

        func displayed(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - 0.5) * width + 0.5, y: (0.5 - point.y) * height + 0.5)
        }

        let box = landmarks.face
        var bounds = CGRect.null
        if let box {
            let topLeft = displayed(CGPoint(x: box.minX, y: box.maxY))
            bounds = CGRect(x: topLeft.x, y: topLeft.y, width: box.width * width, height: box.height * height)
        }
        if framing == .face {
            guard box != nil else { return .findFrame }
            return compare(bounds, minimumHeight: 0.13)
        }
        guard landmarks.hasPose else { return box != nil ? .stepBack : .findFrame }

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
        if cue == .ready, framing == .side, (landmarks.yaw.map { abs($0) < 0.38 } ?? true) {
            return .turnSide
        }
        return cue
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
