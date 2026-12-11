import SwiftUI
import TipKit

/// Teaches the long-press menu on a game.
struct GameMenuTip: Tip {
    var title: Text { Text("More Options") }
    var message: Text? { Text("Touch and hold a game to pick a profile, favorite, quit or hide it.") }
    var image: Image? { Image(systemName: "hand.tap") }
}

/// Teaches how to reach the stream menu, shown while a stream starts.
struct StreamMenuTip: Tip {
    var title: Text { Text("Open the Stream Menu") }
    var message: Text? { Text("Swipe in from the left edge, tap the handle at the top, or hold Start, Select, L1 and R1.") }
    var image: Image? { Image(systemName: "rectangle.topthird.inset.filled") }
}

enum MoonlightTips {
    static func configure() {
        try? Tips.configure([.displayFrequency(.immediate)])
    }
}
