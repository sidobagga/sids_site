import SwiftUI
import MapKit
import Charts
import UniformTypeIdentifiers

@main
struct RunningRoutesApp: App {
    var body: some Scene { WindowGroup { Editor() } }
}

private extension Point {
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

private struct Editor: View {
    @State private var route = Route()
    @State private var history: [Route] = []
    @State private var stats = Stats([])
    @State private var position: MapCameraPosition = .region(.init(center:.init(latitude:37.8715,longitude:-122.2595),latitudinalMeters:5500,longitudinalMeters:5500))
    @State private var moving: Int?
    @State private var busy = false
    @State private var snap = true
    private enum Library: String, Identifiable {
        case board, strava
        var id: String { rawValue }
    }
    @State private var library: Library?
    @State private var importing = false
    @State private var error: String?
    @State private var exportURL: URL?
    private let draft = URL.applicationSupportDirectory.appending(path:"running-route.json")

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                MapReader { reader in
                    Map(position:$position) {
                        ForEach(route.legs.indices,id:\.self) { i in
                            MapPolyline(coordinates: route.legs[i].points.map(\.coordinate))
                                .stroke(.blue,style:StrokeStyle(lineWidth:4,lineCap:.round,dash:route.legs[i].snap ? [] : [2,7]))
                        }
                        ForEach(route.handles.indices,id:\.self) { i in
                            Annotation("Waypoint \(i+1)",coordinate:route.handles[i].coordinate) {
                                Button {
                                    moving = moving == i ? nil : i
                                } label: {
                                    Circle().fill(moving == i ? Color.orange : i == 0 ? .green : .blue)
                                        .frame(width:15,height:15).overlay(Circle().stroke(.white,lineWidth:2)).padding(6)
                                }
                                .disabled(busy).accessibilityLabel("Move waypoint \(i+1)")
                            }.annotationTitles(.hidden)
                        }
                    }
                    .onTapGesture { location in
                        guard !busy, let coord = reader.convert(location,from:.local) else { return }
                        update(Point(lat:coord.latitude,lon:coord.longitude))
                    }
                }
                HStack {
                    Text(moving == nil ? "Tap to extend. Select a dot to move it." : "Tap the new waypoint location.")
                    if moving != nil { Button("Cancel") { moving = nil } }
                }.font(.footnote)
                Picker("Routing",selection:$snap) {
                    Text("Roads & paths").tag(true)
                    Text("Straight line").tag(false)
                }.pickerStyle(.segmented).padding(.horizontal)
                HStack {
                    Text(String(format:"%.2f mi",stats.distance/1609.344))
                    Spacer()
                    Text(stats.gain.map { String(format:"%.0f ft climb",$0*3.28084) } ?? "Climb —")
                }.font(.headline).padding(.horizontal)
                if stats.profile.count > 1 {
                    Chart(stats.profile.indices,id:\.self) { i in
                        AreaMark(x:.value("Miles",stats.profile[i].0/1609.344),y:.value("Feet",stats.profile[i].1*3.28084))
                    }.foregroundStyle(.green.opacity(0.6)).frame(height:72).padding(.horizontal)
                }
                if busy { ProgressView("Updating route…") }
                HStack {
                    Button("Import GPX") { importing = true }
                    Spacer()
                    Button("Undo") { if let previous = history.popLast() { apply(previous, remember:false) } }.disabled(history.isEmpty)
                    Spacer()
                    if let exportURL { ShareLink("Share GPX",item:exportURL) }
                }.padding().disabled(busy)
            }
            .navigationTitle("Running Route Analysis")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .task { if let data = try? Data(contentsOf:draft), let saved = try? JSONDecoder().decode(Route.self,from:data) { apply(saved,remember:false); fit() } }
            .sheet(item: $library) { source in
                RouteLibrary(strava: source == .strava) { selected in
                    apply(selected)
                    fit()
                }
            }
            .fileImporter(isPresented:$importing,allowedContentTypes:[UTType(filenameExtension:"gpx") ?? .xml,.xml]) { result in
                guard case .success(let url) = result else { return }
                busy = true
                Task { @MainActor in
                    defer { busy = false }
                    do {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        if let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size > 25_000_000 { throw RouteError.large }
                        let imported = try GPX().read(Data(contentsOf:url))
                        let points = await Terrain.shared.fill(imported.points,replace:false)
                        apply(Route(track:points,name:imported.name))
                        fit()
                    } catch { self.error = error.localizedDescription }
                }
            }
            .alert("Route editor",isPresented:Binding(get:{error != nil},set:{if !$0 {error=nil}})) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Community board") { library = .board }.disabled(busy)
                }
                ToolbarItem {
                Menu {
                    Button("Import from Strava") { library = .strava }
                    Button("New route") { apply(Route()) }
                } label: { Image(systemName:"ellipsis.circle") }.disabled(busy)
                }
            }
        }
    }

    private func apply(_ next: Route, remember: Bool = true) {
        if remember { history = Array((history + [route]).suffix(20)) }
        moving = nil
        route = next
        stats = Stats(next.points)
        exportURL = nil
        do {
            try FileManager.default.createDirectory(at:draft.deletingLastPathComponent(),withIntermediateDirectories:true)
            try JSONEncoder().encode(next).write(to:draft,options:.atomic)
            if !next.legs.isEmpty {
                let file = URL.temporaryDirectory.appending(path:"Running Route.gpx")
                try GPX.export(next).write(to:file,options:.atomic)
                exportURL = file
            }
        } catch { self.error = error.localizedDescription }
    }

    private func fit() {
        guard !route.points.isEmpty else { return }
        let bounds = route.points.reduce(MKMapRect.null) { rect,p in
            let m = MKMapPoint(p.coordinate)
            return rect.union(MKMapRect(x:m.x,y:m.y,width:1,height:1))
        }
        position = .rect(bounds.insetBy(dx:-max(500,bounds.width*0.15),dy:-max(500,bounds.height*0.15)))
    }

    private func update(_ p: Point) {
        var next = route
        let handles = route.handles
        let index = moving
        let follow = snap
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                if let i = index {
                    if i > 0 { next.legs[i-1] = try await routed(handles[i-1],p,snap:next.legs[i-1].snap) }
                    if i < next.legs.count { next.legs[i] = try await routed(p,handles[i+1],snap:next.legs[i].snap) }
                    if i == 0 { next.start = next.legs.first?.points.first ?? p }
                } else if let last = handles.last {
                    let leg = try await routed(last,p,snap:follow)
                    if next.legs.isEmpty { next.start = leg.points.first }
                    next.legs.append(leg)
                } else { next.start = p }
                apply(next)
            } catch { self.error = error.localizedDescription }
        }
    }
}
