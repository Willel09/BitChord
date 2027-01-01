import Foundation

extension String {
    /// An artist name as shown. "Unknown artist" is stored and compared in
    /// English, so it is translated only here, on the way to the screen.
    var shownArtist: String {
        self == "Unknown artist" ? String(localized: "Unknown artist") : self
    }
}
