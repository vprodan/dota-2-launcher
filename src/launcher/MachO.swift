// A small reader of Mach-O symbol tables, for the text libraries' own check (TextLibs.swift; decisions in Help.swift,
// "The text libraries"): which names a library exports, which it imports and from which library, and the libraries it
// loads. It replaces `nm -gU`, `nm -m` and `otool -L` on Macs without Xcode's tools. Pure: it reads bytes given to it
// (a thin image or a universal file, of which it takes the slice of the CPU asked for) and nothing else; every read is
// bounds-checked, so a truncated or foreign file gives nil, never a crash. Tested by `make -C src test` on images the
// tests build. Exports are what `nm -gU` lists (external, defined, no debugger entries); imports what `nm -u` lists,
// with the library of each from its two-level ordinal (`nm -m`'s "(from ...)").
import Foundation

let machOCPUx86_64: UInt32 = 0x0100_0007
let machOCPUarm64: UInt32 = 0x0100_000c

/// A library an image loads (LC_LOAD_DYLIB and its weak, re-export, lazy and upward forms), in load command order:
/// the n-th is two-level ordinal n.
struct MachODylib: Equatable {
    var path: String
    var currentVersion: UInt32
    var compatibilityVersion: UInt32
    /// The file name dyld matches against DYLD_LIBRARY_PATH: "@loader_path/libpango-1.0.dylib" -> "libpango-1.0.dylib".
    var leaf: String { path.split(separator: "/").last.map(String.init) ?? path }
}

/// A name an image imports. `library`: the leaf name of the library its two-level ordinal names; nil for flat lookup,
/// the image itself, the main executable, or an image not linked two-level.
struct MachOImport: Equatable, Hashable {
    var name: String
    var library: String?
    var weak: Bool
}

struct MachOImage: Equatable {
    var fileType: UInt32 = 0
    var twoLevel = false
    var id: MachODylib?                 // LC_ID_DYLIB: the library's own install name and versions
    var dylibs: [MachODylib] = []
    var exports: Set<String> = []
    var imports: [MachOImport] = []
}

/// Little-endian and big-endian reads that fail on a short buffer.
private struct MachOBytes {
    let data: Data
    let base: Int // data.startIndex + the slice's offset
    let count: Int
    init?(_ data: Data, offset: Int, count: Int) {
        guard offset >= 0, count >= 0, offset <= data.count, count <= data.count - offset else { return nil }
        self.data = data; base = data.startIndex + offset; self.count = count
    }
    func u8(_ at: Int) -> UInt8? { at >= 0 && at < count ? data[base + at] : nil }
    func u16(_ at: Int) -> UInt16? {
        guard at >= 0, at + 2 <= count else { return nil }
        return UInt16(data[base + at]) | UInt16(data[base + at + 1]) << 8
    }
    func u32(_ at: Int) -> UInt32? {
        guard at >= 0, at + 4 <= count else { return nil }
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(data[base + at + i]) << (8 * UInt32(i)) }
        return v
    }
    func u32be(_ at: Int) -> UInt32? { u32(at).map { $0.byteSwapped } }
    func u64be(_ at: Int) -> UInt64? {
        guard let hi = u32be(at), let lo = u32be(at + 4) else { return nil }
        return UInt64(hi) << 32 | UInt64(lo)
    }
    /// A NUL-terminated string at `at`, at most up to `end`.
    func cString(_ at: Int, end: Int) -> String? {
        guard at >= 0, at < min(end, count) else { return nil }
        var i = at
        while i < min(end, count), data[base + i] != 0 { i += 1 }
        return String(decoding: data[(base + at)..<(base + i)], as: UTF8.self)
    }
}

/// The image of `cpu` in `data`: a thin 64-bit Mach-O of that CPU, or its slice in a universal file. nil: not a Mach-O,
/// no such slice, or damaged.
func machOImage(_ data: Data, cpu: UInt32 = machOCPUx86_64) -> MachOImage? {
    guard let whole = MachOBytes(data, offset: 0, count: data.count), let magic = whole.u32be(0) else { return nil }
    if magic == 0xcafe_babe || magic == 0xcafe_babf { // universal: big-endian headers
        let wide = magic == 0xcafe_babf
        guard let n = whole.u32be(4), n <= 64 else { return nil }
        let size = wide ? 32 : 20
        for i in 0..<Int(n) {
            let at = 8 + i * size
            guard let type = whole.u32be(at) else { return nil }
            guard type == cpu else { continue }
            let offset: UInt64?, length: UInt64?
            if wide { offset = whole.u64be(at + 8); length = whole.u64be(at + 16) }
            else { offset = whole.u32be(at + 8).map(UInt64.init); length = whole.u32be(at + 12).map(UInt64.init) }
            guard let o = offset, let l = length, o <= UInt64(Int.max), l <= UInt64(Int.max),
                  let slice = MachOBytes(data, offset: Int(o), count: Int(l)) else { return nil }
            return machOThin(slice, cpu: cpu)
        }
        return nil
    }
    return machOThin(whole, cpu: cpu)
}

private func machOThin(_ b: MachOBytes, cpu: UInt32) -> MachOImage? {
    guard b.u32(0) == 0xfeed_facf, b.u32(4) == cpu, let fileType = b.u32(12), let ncmds = b.u32(16),
          let sizeofcmds = b.u32(20), let flags = b.u32(24) else { return nil }
    let header = 32
    guard Int(sizeofcmds) <= b.count - header else { return nil }
    var image = MachOImage(fileType: fileType, twoLevel: flags & 0x80 != 0) // MH_TWOLEVEL
    var symtab: (symoff: Int, nsyms: Int, stroff: Int, strsize: Int)?
    var at = header
    let end = header + Int(sizeofcmds)
    for _ in 0..<ncmds {
        guard let cmd = b.u32(at), let size = b.u32(at + 4), size >= 8, at + Int(size) <= end else { return nil }
        let dylibCommands: Set<UInt32> = [0xc, 0x8000_0018, 0x8000_001f, 0x20, 0x8000_0023] // load, weak, reexport, lazy, upward
        if cmd == 0x2 { // LC_SYMTAB
            guard let so = b.u32(at + 8), let ns = b.u32(at + 12), let st = b.u32(at + 16), let ss = b.u32(at + 20) else { return nil }
            symtab = (Int(so), Int(ns), Int(st), Int(ss))
        } else if cmd == 0xd || dylibCommands.contains(cmd) { // LC_ID_DYLIB or a loaded library
            guard let nameOffset = b.u32(at + 8), let current = b.u32(at + 16), let compatibility = b.u32(at + 20),
                  nameOffset >= 24, nameOffset < size,
                  let path = b.cString(at + Int(nameOffset), end: at + Int(size)) else { return nil }
            let dylib = MachODylib(path: path, currentVersion: current, compatibilityVersion: compatibility)
            if cmd == 0xd { image.id = dylib } else { image.dylibs.append(dylib) }
        }
        at += Int(size)
    }
    guard let s = symtab else { return image } // no symbol table: nothing exported or imported
    guard s.nsyms <= (b.count - min(s.symoff, b.count)) / 16, s.stroff >= 0, s.strsize >= 0,
          s.stroff <= b.count, s.strsize <= b.count - s.stroff else { return nil }
    let strEnd = s.stroff + s.strsize
    for i in 0..<s.nsyms {
        let e = s.symoff + i * 16
        guard let strx = b.u32(e), let type = b.u8(e + 4), let desc = b.u16(e + 6) else { return nil }
        guard type & 0xe0 == 0, type & 0x01 != 0 else { continue } // no debugger entries; external only (N_STAB, N_EXT)
        guard strx > 0, Int(strx) < s.strsize, let name = b.cString(s.stroff + Int(strx), end: strEnd), !name.isEmpty else { continue }
        switch type & 0x0e { // N_TYPE
        case 0x0: // N_UNDF: an import
            var library: String?
            if image.twoLevel {
                let ordinal = Int(desc >> 8)
                if ordinal >= 1, ordinal <= image.dylibs.count { library = image.dylibs[ordinal - 1].leaf }
            }
            image.imports.append(MachOImport(name: name, library: library, weak: desc & 0x40 != 0)) // N_WEAK_REF
        case 0xc: continue // N_PBUD: a prebound import, not in modern images
        default: image.exports.insert(name) // N_ABS, N_SECT, N_INDR
        }
    }
    return image
}
