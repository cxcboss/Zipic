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
    }
    static let control: CGFloat = 32
    static let thumb: CGFloat = 64
    static let accent = Color(red: 231/255, green: 136/255, blue: 21/255)
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .windowBackgroundColor : NSColor(white: 236/255, alpha: 1)
    })
    static let card = Color(nsColor: .controlBackgroundColor)
}
