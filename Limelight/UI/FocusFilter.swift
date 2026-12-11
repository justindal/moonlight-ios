import AppIntents
import CoreData

/// A stream profile, to pick in a Focus filter.
struct StreamProfileEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Stream Profile"
    static let defaultQuery = StreamProfileQuery()

    let id: String
    let name: String
    let summary: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(summary)")
    }
}

struct StreamProfileQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [StreamProfileEntity] {
        let wanted = Set(identifiers)
        return Self.allProfiles().filter { wanted.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [StreamProfileEntity] {
        Self.allProfiles()
    }

    @MainActor
    private static func allProfiles() -> [StreamProfileEntity] {
        guard let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return [] }
        let request = NSFetchRequest<StreamProfile>(entityName: "StreamProfile")
        request.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]
        let profiles = (try? appDelegate.managedObjectContext.fetch(request)) ?? []
        return profiles.compactMap { profile in
            guard let uuid = profile.uuid, !uuid.isEmpty else { return nil }
            return StreamProfileEntity(
                id: uuid,
                name: profile.name ?? "",
                summary: "\(profile.height)p · \(profile.framerate) fps"
            )
        }
    }
}

/// Streams every PC with one profile while a Focus is on, such as 720p for a Travel Focus.
struct MoonlightFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Set Stream Profile"
    static let description: IntentDescription? = "While this Focus is on, every PC streams with the profile you pick."

    /// The profile the current Focus picked, read by DataManager when a stream starts.
    static let profileKey = "focusProfileUUID"

    @Parameter(title: "Stream Profile")
    var profile: StreamProfileEntity?

    var displayRepresentation: DisplayRepresentation {
        if let profile {
            DisplayRepresentation(title: "\(profile.name)", subtitle: "Used for every PC")
        } else {
            DisplayRepresentation(title: "Each PC's Own Profile")
        }
    }

    func perform() async throws -> some IntentResult {
        // Called again with no profile when the Focus turns off
        if let profile {
            UserDefaults.standard.set(profile.id, forKey: Self.profileKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.profileKey)
        }
        return .result()
    }
}
