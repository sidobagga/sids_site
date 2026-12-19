import SwiftUI
import AuthenticationServices
import CryptoKit

private let apiRoot = URL(string: "https://www.sidbagga.com/api/trails")!
private enum LibraryError: LocalizedError {
    case invalid, login, server(Int)
    var errorDescription: String? {
        switch self {
        case .invalid: "The route data could not be read."
        case .login: "Strava sign-in did not complete. Please connect again."
        case .server(let code): "The server returned HTTP \(code). Please try again."
        }
    }
}

private func request(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
    guard let url = URL(string: apiRoot.absoluteString + path) else { throw LibraryError.invalid }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    req.httpMethod = method
    req.httpBody = body
    if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
    let (data, response) = try await URLSession.shared.data(for: req)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw LibraryError.server(status) }
    return data
}

private struct BoardEntry: Decodable, Identifiable {
    let id, title, username: String
    let distanceM: Double
}
private struct BoardPage: Decodable { let trails: [BoardEntry]; let nextOffset: Int? }
private struct BoardDetail: Decodable {
    struct Trail: Decodable {
        let title, polyline: String
        let elevations: [Double?]
        func route() throws -> Route {
            var bytes = ArraySlice(polyline.utf8)
            func delta() throws -> Int {
                var result = 0
                for shift in stride(from: 0, through: 30, by: 5) {
                    guard let b = bytes.popFirst(), (63...126).contains(b) else { throw LibraryError.invalid }
                    let v = Int(b)-63
                    result |= (v & 31) << shift
                    if v < 32 { return result & 1 == 0 ? result >> 1 : ~(result >> 1) }
                }
                throw LibraryError.invalid
            }
            var points: [Point] = [], lat = 0, lon = 0
            while !bytes.isEmpty {
                lat += try delta()
                lon += try delta()
                guard abs(lat) <= 9000000, abs(lon) <= 18000000 else { throw LibraryError.invalid }
                points.append(Point(lat: Double(lat)/1e5, lon: Double(lon)/1e5,
                                    ele: points.count < elevations.count ? elevations[points.count] : nil))
            }
            guard points.count >= 2 else { throw LibraryError.invalid }
            return Route(track: points, name: title)
        }
    }
    let trail: Trail
}
private struct Activity: Decodable, Identifiable {
    let id, name, startLocal: String
    let distanceM: Double
}
private struct ActivityPage: Decodable { let activities: [Activity]; let nextPage: Int? }
private struct Connection: Decodable { let connected: Bool }
private struct Streams: Decodable { let points: [[Double?]] }

struct RouteLibrary: View {
    let strava: Bool
    let select: (Route) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var authentication
    @State private var board: [BoardEntry] = []
    @State private var activities: [Activity] = []
    @State private var connected = false
    @State private var cursor: Int?
    @State private var loading = false
    @State private var message: String?

    private func load(_ page: Int) async throws {
        if strava {
            let list = try JSONDecoder().decode(ActivityPage.self, from: await request("/strava/activities?page=\(page)"))
            activities += list.activities
            cursor = list.nextPage
        } else {
            let list = try JSONDecoder().decode(BoardPage.self, from: await request("?offset=\(page)"))
            board += list.trails
            cursor = list.nextOffset
        }
    }

    private func perform(_ action: @MainActor () async throws -> Void) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        message = nil
        do { try await action() }
        catch LibraryError.server(401) { connected = false; activities = []; cursor = nil; message = "Reconnect Strava to continue." }
        catch { message = error.localizedDescription }
    }

    private func login() async throws {
        let verifier = (0..<32).map { _ in String(format:"%02x", UInt8.random(in:0...255)) }.joined()
        let challenge = SHA256.hash(data:Data(verifier.utf8)).map { String(format:"%02x",$0) }.joined()
        let url = URL(string:apiRoot.absoluteString + "/strava/mobile?challenge=" + challenge)!
        let back = try await authentication.authenticate(using:url,callbackURLScheme:"runningroutes",preferredBrowserSession:.ephemeral)
        guard back.host == "strava", let ticket = URLComponents(url:back,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name == "ticket"})?.value else { throw LibraryError.login }
        _ = try await request("/strava/mobile",method:"POST",body:JSONEncoder().encode(["verifier":verifier,"ticket":ticket]))
        connected = true
        try await load(1)
    }

    var body: some View {
        NavigationStack {
            List {
                if strava && !connected {
                    Button("Connect with Strava") { Task { await perform { try await login() } } }
                }
                ForEach(board) { item in
                    Button {
                        Task { await perform {
                            let detail = try JSONDecoder().decode(BoardDetail.self,from:await request("/" + item.id))
                            select(try detail.trail.route())
                            dismiss()
                        } }
                    } label: { row(item.title, item.distanceM, "@" + item.username) }
                }
                ForEach(activities) { item in
                    Button {
                        Task { await perform {
                            let stream = try JSONDecoder().decode(Streams.self,from:await request("/strava/activities/" + item.id))
                            let points = try stream.points.map { row -> Point in
                                guard row.count >= 2, let lat = row[0], let lon = row[1], abs(lat)<=90, abs(lon)<=180 else { throw LibraryError.invalid }
                                return Point(lat:lat,lon:lon,ele:row.count>2 ? row[2] : nil)
                            }
                            guard points.count >= 2 else { throw LibraryError.invalid }
                            select(Route(track:await Terrain.shared.fill(points,replace:false),name:item.name))
                            dismiss()
                        } }
                    } label: { row(item.name,item.distanceM,String(item.startLocal.prefix(10))) }
                }
                if let cursor {
                    Button("Load more") { Task { await perform { try await load(cursor) } } }
                }
                if let message { Text(message).foregroundStyle(.secondary) }
                if !loading && message == nil && cursor == nil && board.isEmpty && activities.isEmpty && (!strava || connected) {
                    Text(strava ? "No GPS activities found." : "No shared routes yet.")
                }
                if strava && connected {
                    Button("Disconnect Strava") { Task { await perform {
                        _ = try await request("/strava/disconnect",method:"POST")
                        activities = []; connected = false; cursor = nil
                    } } }
                    Text("Powered by Strava").font(.caption)
                }
            }
            .disabled(loading)
            .overlay { if loading { ProgressView() } }
            .navigationTitle(strava ? "Strava activities" : "Community board")
            .toolbar { Button("Close") { dismiss() }.disabled(loading) }
            .interactiveDismissDisabled(loading)
            .task { await perform {
                if strava { connected = try JSONDecoder().decode(Connection.self,from:await request("/strava/me")).connected }
                if !strava || connected { try await load(strava ? 1 : 0) }
            } }
        }
    }

    private func row(_ title: String, _ distance: Double, _ subtitle: String) -> some View {
        VStack(alignment:.leading) {
            Text(title).font(.headline)
            Text(String(format:"%.2f mi · %@",distance/1609.344,subtitle)).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
