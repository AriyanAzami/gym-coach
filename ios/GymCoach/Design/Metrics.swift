import CoreGraphics

enum Space {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 20
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

enum Radius {
    static let plate: CGFloat = 20
    static let card: CGFloat = 16
    static let row: CGFloat = 12
}

/// Touch targets at the rack are larger than the 44 pt system minimum: a
/// chalked thumb between sets is not precise.
enum Hit {
    static let minimum: CGFloat = 52
}
