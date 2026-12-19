import Foundation
import CoreGraphics
import ImageIO

actor Terrain {
    static let shared = Terrain()
    private let cache = NSCache<NSString, NSData>()
    init() { cache.totalCostLimit = 32 * 1024 * 1024 }
    private func pixels(_ x: Int, _ y: Int) async throws -> NSData {
        let key = "\(x)/\(y)"
        if let data = cache.object(forKey: key as NSString) { return data }
        let url = URL(string:"https://s3.amazonaws.com/elevation-tiles-prod/terrarium/13/\(key).png")!
        let (raw, response) = try await URLSession.shared.data(from:url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let src = CGImageSourceCreateWithData(raw as CFData,nil),
              let image = CGImageSourceCreateImageAtIndex(src,0,nil), image.width == 256, image.height == 256 else { throw RouteError.routing }
        var bytes = [UInt8](repeating:0,count:256*256*4)
        try bytes.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data:buf.baseAddress,width:256,height:256,bitsPerComponent:8,bytesPerRow:1024,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw RouteError.routing }
            ctx.draw(image,in:CGRect(x:0,y:0,width:256,height:256))
        }
        let data = Data(bytes) as NSData
        cache.setObject(data,forKey:key as NSString,cost:data.length)
        return data
    }
    func fill(_ input: [Point], replace: Bool) async -> [Point] {
        var output = input
        do {
            for i in input.indices where replace || input[i].ele == nil {
                try Task.checkCancellation()
                let p = input[i], world = 8192*256
                let gx = (p.lon+180)/360*Double(world)-0.5
                let s = sin(min(85.0511,max(-85.0511,p.lat)) * .pi/180)
                let gy = (0.5-log((1+s)/(1-s))/(4 * .pi))*Double(world)-0.5
                let x = Int(floor(gx)), y = Int(floor(gy))
                var height = 0.0
                for dy in 0...1 { for dx in 0...1 {
                    let px = (x+dx+world)%world, py = min(world-1,max(0,y+dy))
                    let tile = try await pixels(px/256,py/256)
                    let rgb = tile.bytes.assumingMemoryBound(to:UInt8.self) + ((py%256)*256+px%256)*4
                    let fx = gx-Double(x), fy = gy-Double(y)
                    height += (Double(rgb[0])*256+Double(rgb[1])+Double(rgb[2])/256-32768)*(dx==1 ? fx : 1-fx)*(dy==1 ? fy : 1-fy)
                }}
                output[i].ele = (height*10).rounded()/10
            }
            return output
        } catch { return input }
    }
}

func routed(_ a: Point, _ b: Point, snap: Bool) async throws -> Leg {
    var url = URLComponents(string:"https://www.sidbagga.com/api/trails/route-snap")!
    url.queryItems = ["from":"\(a.lat),\(a.lon)", "to":"\(b.lat),\(b.lon)", "profile":"trekking", "mode":snap ? "snap" : "straight"].map { URLQueryItem(name:$0.key,value:$0.value) }
    let (data,response) = try await URLSession.shared.data(from:url.url!)
    struct Reply: Decodable { let points: [[Double?]] }
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RouteError.routing }
    let coords = try JSONDecoder().decode(Reply.self,from:data).points
    let points = coords.compactMap { row -> Point? in
        guard row.count >= 2, let lat = row[0], let lon = row[1], abs(lat)<=90, abs(lon)<=180 else { return nil }
        return Point(lat:lat,lon:lon,ele:row.count>2 ? row[2] : nil)
    }
    guard points.count >= 2 else { throw RouteError.routing }
    var start = a, end = b
    start.ele = points.first?.ele
    end.ele = points.last?.ele
    return Leg(points:await Terrain.shared.fill(snap ? [start]+points+[end] : points, replace:true),snap:snap)
}
