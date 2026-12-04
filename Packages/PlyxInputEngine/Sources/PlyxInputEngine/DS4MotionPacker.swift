import Foundation

/// Converts calibrated IMU telemetry into DualShock 4 motion packet units (deg/s and m/s^2).
public enum DS4MotionPacker {
    public static let radiansToDegrees: Float = 180.0 / Float.pi
    public static let standardGravityMetersPerSecSq: Float = 9.80665

    public static func pack(
        calibratedRate: Vec3,
        userAccelerationG: Vec3,
        orientation: DeviceOrientationMode,
        gyroActive: Bool
    ) -> DS4MotionPacket {
        let resolvedRate = OrientationResolver.resolve(calibratedRate, orientation: orientation)
        let resolvedAccel = OrientationResolver.resolve(userAccelerationG, orientation: orientation)

        let gyroDegPerSec: Vec3
        if gyroActive {
            gyroDegPerSec = Vec3(
                x: resolvedRate.x * radiansToDegrees,
                y: -resolvedRate.y * radiansToDegrees,
                z: -resolvedRate.z * radiansToDegrees
            )
        } else {
            gyroDegPerSec = .zero
        }

        let accelMetersPerSecSq = Vec3(
            x: resolvedAccel.x * standardGravityMetersPerSecSq,
            y: resolvedAccel.y * standardGravityMetersPerSecSq,
            z: resolvedAccel.z * standardGravityMetersPerSecSq
        )

        return DS4MotionPacket(
            gyroDegPerSec: gyroDegPerSec,
            accelMetersPerSecSq: accelMetersPerSecSq
        )
    }
}
