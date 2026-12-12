import TVServices

/// Shows the recently played games on the Apple TV home screen when Moonlight is in the top row.
/// The app writes the games to the shared app group, as it does for the iOS widget.
class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        guard let snapshot = WidgetSnapshot.load(), !snapshot.games.isEmpty else {
            completionHandler(nil)
            return
        }

        let items = snapshot.games.map { game in
            let item = TVTopShelfSectionedItem(identifier: game.id)
            item.title = game.name
            item.imageShape = .poster
            if let art = WidgetSnapshot.artURL(game.artFile) {
                item.setImageURL(art, for: [.screenScale1x, .screenScale2x])
            }
            // Selecting a game or pressing play starts it, like the iOS widget
            let action = TVTopShelfAction(url: WidgetSnapshot.playURL(gameID: game.id))
            item.displayAction = action
            item.playAction = action
            return item
        }

        let section = TVTopShelfItemCollection(items: items)
        section.title = String(localized: "Recently Played")
        completionHandler(TVTopShelfSectionedContent(sections: [section]))
    }
}
