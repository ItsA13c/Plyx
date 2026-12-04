import Foundation

/// Maps orientation-resolved 3D angular velocity and gravity into 2D `(yawOrRollX, pitchY)`
/// where turning/rolling right is `+X` and pitching up is `+Y`.
public enum CoordinateSpaceMapper {
    public static func map(
        calibratedRate: Vec3,
        gravity: Vec3,
        orientation: DeviceOrientationMode,
        space: GyroCoordinateSpace
    ) -> Vec2 {
        let rate = OrientationResolver.resolve(calibratedRate, orientation: orientation)

        switch space {
        case .playerSpace:
            let resolvedGravity = OrientationResolver.resolve(gravity, orientation: orientation)
            let gravMag = sqrtf(
                resolvedGravity.x * resolvedGravity.x +
                resolvedGravity.y * resolvedGravity.y +
                resolvedGravity.z * resolvedGravity.z
            )

            let worldYawRight: Float
            if gravMag > 1e-5 {
                let normalizedNegGravity = Vec3(
                    x: -resolvedGravity.x / gravMag,
                    y: -resolvedGravity.y / gravMag,
                    z: -resolvedGravity.z / gravMag
                )
                // Turning clockwise (right) around world-up has negative dot with world-up (-gravity).
                let dotWorldUp =
                    rate.x * normalizedNegGravity.x +
                    rate.y * normalizedNegGravity.y +
                    rate.z * normalizedNegGravity.z
                worldYawRight = -dotWorldUp
            } else {
                worldYawRight = -rate.y
            }

            return Vec2(x: worldYawRight, y: rate.x)

        case .localYaw:
            return Vec2(x: -rate.y, y: rate.x)

        case .localRoll:
            return Vec2(x: -rate.z, y: rate.x)
        }
    }
}
