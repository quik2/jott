// DMGLayout: writes the Finder layout (.DS_Store) of a mounted, writable disk
// image: icon view, window size, icon size, background picture and icon
// positions. Used by Tools/package.sh instead of scripting Finder, so
// packaging needs no Automation permission and gives the same bytes every time.
//
//   DMGLayout --volume <mount point> --volume-name <name>
//             --background <path inside the volume, e.g. .background/background.tiff>
//             --window <w>x<h> [--window-origin <x>,<y>] --icon-size <points>
//             --item "<file name>=<x>,<y>" [--item ...]
//
// Icon positions are icon centres in points from the window's top-left. The
// file format is the one documented by Mark Mentovai and implemented by the
// Python ds_store / mac_alias packages (buddy allocator, one B-tree leaf).

import Foundation

// MARK: - Arguments

struct Options {
    var volume = ""
    var volumeName = ""
    var background = ""
    var window = (width: 660, height: 400)
    var origin = (x: 200, y: 120)
    var iconSize = 128
    var items: [(name: String, x: Int, y: Int)] = []
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("DMGLayout: \(message)\n".data(using: .utf8)!)
    exit(1)
}

func parse() -> Options {
    var o = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    func next() -> String { guard !args.isEmpty else { fail("missing value") }; return args.removeFirst() }
    func pair(_ s: String, _ sep: Character) -> (Int, Int) {
        let parts = s.split(separator: sep).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 else { fail("bad pair \(s)") }
        return (parts[0], parts[1])
    }
    while !args.isEmpty {
        switch args.removeFirst() {
        case "--volume": o.volume = next()
        case "--volume-name": o.volumeName = next()
        case "--background": o.background = next()
        case "--window": let p = pair(next(), "x"); o.window = (p.0, p.1)
        case "--window-origin": let p = pair(next(), ","); o.origin = (p.0, p.1)
        case "--icon-size": o.iconSize = Int(next()) ?? 128
        case "--item":
            let spec = next()
            guard let eq = spec.lastIndex(of: "=") else { fail("bad item \(spec)") }
            let p = pair(String(spec[spec.index(after: eq)...]), ",")
            o.items.append((String(spec[..<eq]), p.0, p.1))
        case let other: fail("unknown argument \(other)")
        }
    }
    guard !o.volume.isEmpty, !o.volumeName.isEmpty, !o.background.isEmpty else { fail("--volume, --volume-name and --background are required") }
    return o
}

// MARK: - Big-endian writer

struct Writer {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u16(_ v: UInt16) { data.append(contentsOf: [UInt8(v >> 8), UInt8(v & 0xff)]) }
    mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
    mutating func u32(_ v: UInt32) { for s in [24, 16, 8, 0] { data.append(UInt8((v >> UInt32(s)) & 0xff)) } }
    mutating func bytes(_ b: Data) { data.append(b) }
    mutating func ascii(_ s: String) { data.append(s.data(using: .ascii)!) }
    mutating func utf16(_ s: String) { for unit in s.utf16 { u16(unit) } }
    mutating func zeros(_ n: Int) { data.append(Data(count: n)) }
    /// Fixed-size Pascal string (length byte, MacRoman bytes, zero padding).
    mutating func pascal(_ s: String, size: Int) {
        let b = s.data(using: .macOSRoman, allowLossyConversion: true) ?? Data()
        let n = min(b.count, size - 1)
        u8(UInt8(n)); bytes(b.prefix(n)); zeros(size - 1 - n)
    }
}

// MARK: - Alias record (version 2), for Finder's backgroundImageAlias

let hfsEpochOffset: TimeInterval = 2_082_844_800

func hfsDate(_ date: Date?) -> UInt32 {
    guard let date else { return 0 }
    return UInt32(clamping: Int64(date.timeIntervalSince1970 + hfsEpochOffset))
}

func inode(_ path: String) -> UInt32 {
    var st = stat()
    guard stat(path, &st) == 0 else { fail("cannot stat \(path)") }
    return UInt32(truncatingIfNeeded: st.st_ino)
}

func aliasRecord(volume: String, volumeName: String, relativePath: String) -> Data {
    let fileURL = URL(fileURLWithPath: volume).appendingPathComponent(relativePath)
    let parentURL = fileURL.deletingLastPathComponent()
    let fileName = fileURL.lastPathComponent
    let parentName = parentURL.lastPathComponent
    let volumeCreated = (try? URL(fileURLWithPath: volume).resourceValues(forKeys: [.volumeCreationDateKey]))?.volumeCreationDate
    let fileCreated = (try? fileURL.resourceValues(forKeys: [.creationDateKey]))?.creationDate

    var w = Writer()
    w.zeros(4)                       // application info
    w.u16(0)                         // record size, patched below
    w.u16(2)                         // version
    w.u16(0)                         // kind: file
    w.pascal(volumeName, size: 28)
    w.u32(hfsDate(volumeCreated))
    w.ascii("H+")
    w.u16(5)                         // ejectable disk
    w.u32(inode(parentURL.path))     // parent directory CNID (inode on HFS+)
    w.pascal(fileName, size: 64)
    w.u32(inode(fileURL.path))
    w.u32(hfsDate(fileCreated))
    w.zeros(4); w.zeros(4)           // creator, type
    w.i16(-1); w.i16(-1)             // levels from / to
    w.u32(0)                         // volume attributes
    w.zeros(2)                       // volume filesystem id
    w.zeros(10)                      // reserved

    func tag(_ t: Int16, _ payload: Data) {
        w.i16(t); w.u16(UInt16(payload.count)); w.bytes(payload)
        if payload.count % 2 == 1 { w.u8(0) }
    }
    func utf16Payload(_ s: String) -> Data {
        var p = Writer(); p.u16(UInt16(s.utf16.count)); p.utf16(s); return p.data
    }
    tag(0, parentName.data(using: .macOSRoman, allowLossyConversion: true) ?? Data())
    let carbonPath = ([volumeName] + relativePath.split(separator: "/").map(String.init)).joined(separator: ":")
    tag(2, carbonPath.data(using: .macOSRoman, allowLossyConversion: true) ?? Data())
    tag(14, utf16Payload(fileName))
    tag(15, utf16Payload(volumeName))
    tag(18, ("/" + relativePath).data(using: .utf8)!)
    tag(19, "/Volumes/\(volumeName)".data(using: .utf8)!)
    w.i16(-1); w.u16(0)              // end of tags

    var out = w.data
    let size = UInt16(out.count)
    out[4] = UInt8(size >> 8); out[5] = UInt8(size & 0xff)
    return out
}

// MARK: - Records

struct Record {
    let name: String
    let code: String
    let payload: Data   // type code + value

    func encoded() -> Data {
        var w = Writer()
        w.u32(UInt32(name.utf16.count)); w.utf16(name); w.ascii(code); w.bytes(payload)
        return w.data
    }
}

func blob(_ d: Data) -> Data { var w = Writer(); w.ascii("blob"); w.u32(UInt32(d.count)); w.bytes(d); return w.data }
func long(_ v: UInt32) -> Data { var w = Writer(); w.ascii("long"); w.u32(v); return w.data }
func type4(_ s: String) -> Data { var w = Writer(); w.ascii("type"); w.ascii(s); return w.data }

func plist(_ dict: [String: Any]) -> Data {
    do { return try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) }
    catch { fail("plist: \(error)") }
}

// MARK: - Buddy allocator file with one B-tree leaf

func storeFile(records: [Record]) -> Data {
    let sorted = records.sorted {
        let a = $0.name.lowercased(), b = $1.name.lowercased()
        return a != b ? a < b : Array($0.code.utf8).lexicographicallyPrecedes(Array($1.code.utf8))
    }
    // Layout (offsets from byte 4 of the file): header 0..<32, DSDB block
    // 32..<64, allocator root 2048..<4096, leaf node 4096..<8192.
    let dsdbOffset: UInt32 = 32, rootOffset: UInt32 = 2048, leafOffset: UInt32 = 4096
    func address(_ offset: UInt32, log2size: UInt32) -> UInt32 { offset | log2size }

    var leaf = Writer()
    leaf.u32(0)                      // leaf: no child pointer
    leaf.u32(UInt32(sorted.count))
    for r in sorted { leaf.bytes(r.encoded()) }
    guard leaf.data.count <= 4096 else { fail("too many records for one node") }

    var dsdb = Writer()
    dsdb.u32(2)                      // root node: block 2 (the leaf)
    dsdb.u32(0)                      // internal levels
    dsdb.u32(UInt32(sorted.count))   // records
    dsdb.u32(1)                      // nodes
    dsdb.u32(0x1000)                 // page size

    var root = Writer()
    let blocks = [address(rootOffset, log2size: 11), address(dsdbOffset, log2size: 5), address(leafOffset, log2size: 12)]
    root.u32(UInt32(blocks.count)); root.u32(0)
    for b in blocks { root.u32(b) }
    root.zeros(4 * (256 - blocks.count % 256))
    root.u32(1)                      // table of contents
    root.u8(4); root.ascii("DSDB"); root.u32(1)
    // Free lists for a 2^31 space with the four blocks above in use.
    for i in 0..<32 {
        var free: [UInt32] = []
        if (6...10).contains(i) { free = [UInt32(1) << UInt32(i)] }
        if (13...30).contains(i) { free = [UInt32(1) << UInt32(i)] }
        root.u32(UInt32(free.count)); for f in free { root.u32(f) }
    }
    guard root.data.count <= 2048 else { fail("allocator root too large") }

    var file = Data(count: 4 + 8192)
    var header = Writer()
    header.u32(1); header.ascii("Bud1")
    header.u32(rootOffset); header.u32(2048); header.u32(rootOffset)
    header.bytes(Data([0x00, 0x00, 0x10, 0x0c, 0x00, 0x00, 0x00, 0x87, 0x00, 0x00, 0x20, 0x0b, 0x00, 0x00, 0x00, 0x00]))
    func put(_ d: Data, at offset: Int) { file.replaceSubrange(offset..<(offset + d.count), with: d) }
    put(header.data, at: 0)
    put(dsdb.data, at: 4 + Int(dsdbOffset))
    put(root.data, at: 4 + Int(rootOffset))
    put(leaf.data, at: 4 + Int(leafOffset))
    return file
}

// MARK: - Main

let o = parse()
let volumeURL = URL(fileURLWithPath: o.volume)
let backgroundURL = volumeURL.appendingPathComponent(o.background)
guard FileManager.default.fileExists(atPath: backgroundURL.path) else { fail("background not found in the volume: \(o.background)") }
for item in o.items where !FileManager.default.fileExists(atPath: volumeURL.appendingPathComponent(item.name).path) {
    fail("item not found in the volume: \(item.name)")
}

let alias = aliasRecord(volume: o.volume, volumeName: o.volumeName, relativePath: o.background)
let bookmark: Data
do { bookmark = try backgroundURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
catch { fail("bookmark: \(error)") }

var records: [Record] = [
    Record(name: ".", code: "bwsp", payload: blob(plist([
        "ContainerShowSidebar": false, "PreviewPaneVisibility": false, "ShowPathbar": false,
        "ShowSidebar": false, "ShowStatusBar": false, "ShowTabView": false, "ShowToolbar": false,
        "SidebarWidth": 0,
        "WindowBounds": "{{\(o.origin.x), \(o.origin.y)}, {\(o.window.width), \(o.window.height)}}",
    ]))),
    Record(name: ".", code: "icvp", payload: blob(plist([
        "arrangeBy": "none", "backgroundColorBlue": 1.0, "backgroundColorGreen": 1.0, "backgroundColorRed": 1.0,
        "backgroundImageAlias": alias, "backgroundType": 2, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
        "gridSpacing": 100.0, "iconSize": Double(o.iconSize), "labelOnBottom": true, "showIconPreview": true,
        "showItemInfo": false, "textSize": 13.0, "viewOptionsVersion": 1,
    ]))),
    Record(name: ".", code: "pBBk", payload: blob(bookmark)),
    Record(name: ".", code: "vSrn", payload: long(1)),
    Record(name: ".", code: "vstl", payload: type4("icnv")),
]
for item in o.items {
    var w = Writer(); w.u32(UInt32(item.x)); w.u32(UInt32(item.y)); w.u32(0xffff_ffff); w.u32(0xffff_0000)
    records.append(Record(name: item.name, code: "Iloc", payload: blob(w.data)))
}

let out = volumeURL.appendingPathComponent(".DS_Store")
do { try storeFile(records: records).write(to: out) } catch { fail("write: \(error)") }
print("Wrote \(out.path) (\(records.count) records)")
