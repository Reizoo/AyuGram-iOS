import Foundation
import UIKit
import AsyncDisplayKit
import Display
import AppBundle

/// Snow over the chat's wallpaper, under the messages (ported from Swiftgram's SGNY).
final class AyuSnowNode: ASDisplayNode {
    private var emitterLayer: CAEmitterLayer?

    func updateLayout(size: CGSize) {
        let emitterLayer: CAEmitterLayer
        if let current = self.emitterLayer {
            emitterLayer = current
        } else {
            emitterLayer = CAEmitterLayer()
            self.emitterLayer = emitterLayer
            self.isUserInteractionEnabled = false
            self.layer.addSublayer(emitterLayer)
            self.layer.masksToBounds = true

            emitterLayer.emitterShape = .circle
            emitterLayer.emitterMode = .surface
            emitterLayer.renderMode = .oldestLast

            let cell = CAEmitterCell()
            cell.contents = UIImage(bundleImageName: "AyuSnowflake")?.cgImage
            cell.name = "snow"
            cell.scale = 0.04
            cell.scaleRange = 0.15
            cell.birthRate = 10.0
            cell.lifetime = 55.0
            cell.velocity = 1.0
            cell.velocityRange = -1.5
            cell.xAcceleration = 0.33
            cell.yAcceleration = 1.0
            cell.emissionRange = .pi
            cell.spin = -28.6 * (.pi / 180.0)
            cell.spinRange = 57.2 * (.pi / 180.0)
            cell.color = UIColor.white.withAlphaComponent(0.58).cgColor
            if ProcessInfo.processInfo.isLowPowerModeEnabled || UIAccessibility.isReduceMotionEnabled {
                cell.birthRate /= 3.0
            }
            emitterLayer.emitterCells = [cell]
        }
        emitterLayer.emitterPosition = CGPoint(x: 0.0, y: -size.height / 8.0)
        emitterLayer.emitterSize = CGSize(width: size.width * 1.5, height: size.height)
        emitterLayer.frame = CGRect(origin: CGPoint(), size: size)
    }
}
