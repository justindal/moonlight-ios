import SwiftUI
import WidgetKit

@main
struct MoonlightWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RecentGamesWidget()
        PlayGameControl()
        StreamActivityWidget()
    }
}
