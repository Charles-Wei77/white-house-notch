import SwiftUI

/// What the notch is painted with, closed wings included. `surface == nil` is the original
/// dark look (black notch, black-to-slate open notch).
struct NotchTheme: Equatable {
    var surface: Color?
    var scheme: ColorScheme

    static let dark = NotchTheme(surface: nil, scheme: .dark)
    static let light = NotchTheme(surface: Color(white: 0.96), scheme: .light)
}
