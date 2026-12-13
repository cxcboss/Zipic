import SwiftUI

enum ZipicTheme {
    enum Space {
        static let xs: CGFloat = 4, sm: CGFloat = 8, md: CGFloat = 12, lg: CGFloat = 16, page: CGFloat = 20, xl: CGFloat = 24, xxl: CGFloat = 32
    }
    enum Radius { static let sm: CGFloat = 6, md: CGFloat = 10, lg: CGFloat = 14 }
    enum TypeScale {
        static let title = Font.system(size: 22, weight: .semibold)
        static let heading = Font.system(size: 16, weight: .semibold)
        static let body = Font.system(size: 14)
        static let caption = Font.system(size: 12)
        static let dropSymbol = Font.system(size: 52, weight: .light)
    }
    enum Layout {
        static let settingsHeight: CGFloat = 352
        static let progressWidth: CGFloat = 112
        static let dropWidth: CGFloat = 144, dropHeight: CGFloat = 104
        static let inputMin: CGFloat = 48, inputIdeal: CGFloat = 92, inputMax: CGFloat = 120
        static let resizeWidth: CGFloat = 208, compressionWidth: CGFloat = 240
    }
    static let pressAnimation = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.1)
    static let dropOutline = StrokeStyle(lineWidth: 2, dash: [8, 8])
    static let control: CGFloat = 32
    static let thumb: CGFloat = 64
    static let accent = Color(red: 231/255, green: 136/255, blue: 21/255)
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .windowBackgroundColor : NSColor(white: 236/255, alpha: 1)
    })
    static let card = Color(nsColor: .controlBackgroundColor)
}
