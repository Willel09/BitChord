import Foundation

/// The avatar cache across launches, with and without a network.
///
///     bash scripts/check-avatar-toolbar.sh
///
/// `save <dir>` plays the online launch with a stand-in fetch; `offline <dir>`
/// is a fresh process using the real downloader, run with networking denied.
@main
enum AvatarOfflineTests {
    static let mine = "https://lh3.googleusercontent.com/mine=s88"
    static let other = "https://lh3.googleusercontent.com/other=s88"
    static let channel = "https://lh3.googleusercontent.com/channel=s88"

    static func main() async throws {
        let arguments = CommandLine.arguments
        let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
        if arguments[1] == "save" {
            let online = AvatarStore(directory: directory) { Data($0.absoluteString.utf8) }
            for address in [mine, other, channel] {
                expect(await online.refresh(address) != nil, "online fetch must save")
            }
            expect(await online.refresh(mine) == nil, "one fetch per launch")
            online.remember(AvatarIdentity(name: "Me", email: "me@x", photoUrl: mine), account: "a", profile: "p")
            online.remember(AvatarIdentity(name: "You", email: "you@x", photoUrl: other), account: "b", profile: "p")
            return
        }

        let store = AvatarStore(directory: directory)
        // Proof the network really is gone, so the rest means something.
        do {
            _ = try await AvatarStore.download(URL(string: mine)!)
            expect(false, "network must be unavailable")
        } catch {
            print("network unavailable: \((error as? URLError)?.code.rawValue ?? 0)")
        }
        expect(await store.refresh(mine) == nil, "offline refresh yields nothing")
        expect(store.identity(account: "a", profile: "p")?.photoUrl == mine, "identity survives relaunch")
        expect(store.cached(mine) == Data(mine.utf8), "picture loads offline")
        expect(store.identity(account: "a", profile: "q") == nil, "no other channel's identity")
        expect(store.identity(account: "c", profile: "p") == nil, "no other account's identity")

        store.forget(account: "a", alsoRemoving: [channel])
        expect(store.identity(account: "a", profile: "p") == nil, "sign-out clears identity")
        expect(store.cached(mine) == nil, "sign-out clears picture")
        expect(store.cached(channel) == nil, "sign-out clears channel pictures")
        expect(store.cached(other) != nil, "the other account keeps its picture")
        print("avatar offline tests passed")
    }

    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fatalError(message) }
    }
}
