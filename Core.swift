import Foundation
import CryptoKit
import Darwin

typealias Report = (String) -> Void
let fatLimit: Int64 = 4_294_967_295
let fm = FileManager.default
func problem(_ s: String) -> NSError { NSError(domain:"Drive Split",code:1,userInfo:[NSLocalizedDescriptionKey:s]) }
func pretty(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount:n,countStyle:.file) }
func size(_ u: URL) throws -> Int64 { try (fm.attributesOfItem(atPath:u.path)[.size] as? NSNumber)?.int64Value ?? 0 }
struct Volume {
    var name: String
    var limit: Int64?
    var known: Bool
    var free: Int64
}
func volume(_ url: URL) throws -> Volume {
    var s = statfs()
    guard statfs(url.path,&s) == 0 else { throw problem("Cannot inspect the selected destination.") }
    let name = withUnsafeBytes(of:&s.f_fstypename) { String(cString:$0.bindMemory(to:CChar.self).baseAddress!) }
    let fat = ["msdos","msdosfs","fat32"].contains(name)
    let large = ["apfs","exfat","hfs","ntfs"].contains(name)
    return Volume(name:name, limit:fat ? fatLimit : nil,known:fat || large,free:Int64(s.f_bavail)*Int64(s.f_bsize))
}
struct Piece: Codable { var name:String; var bytes:Int64; var sha256:String }
struct Manifest: Codable { var version:Int; var filename:String; var bytes:Int64; var parts:[Piece] }
func safeName(_ s:String) -> Bool { !s.isEmpty && s != "." && s != ".." && !s.contains("/") && !s.contains("\u{0}") }
func stage<T>(_ parent:URL,_ job:(URL)throws->T) throws -> T {
    let u = parent.appendingPathComponent(".DriveSplit-" + UUID().uuidString)
    try fm.createDirectory(at:u,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:u) }
    return try job(u)
}
func output(_ u:URL) throws -> FileHandle {
    guard fm.createFile(atPath:u.path,contents:nil) else { throw problem("Cannot create a file at the destination.") }
    return try FileHandle(forWritingTo:u)
}
func digest(_ u:URL) throws -> String {
    let h = try FileHandle(forReadingFrom:u)
    defer { try? h.close() }
    var hash = SHA256()
    while let d = try h.read(upToCount:2<<20), !d.isEmpty { hash.update(data:d) }
    return hash.finalize().map { String(format:"%02x",$0) }.joined()
}
func stream(_ src:FileHandle,_ out:FileHandle,_ maxBytes:Int64,_ progress:(Int64)->Void) throws -> (Int64,String) {
    var n:Int64 = 0
    var hash = SHA256()
    while n < maxBytes {
        guard let d = try src.read(upToCount:Int(min(2<<20,maxBytes-n))), !d.isEmpty else { break }
        hash.update(data:d)
        try out.write(contentsOf:d)
        n += Int64(d.count)
        progress(n)
    }
    return (n, hash.finalize().map { String(format:"%02x",$0) }.joined())
}
func writePiece(_ input:FileHandle,_ url:URL,_ limit:Int64,_ progress:(Int64)->Void) throws -> Piece {
    let out = try output(url)
    defer { try? out.close() }
    let (n,h) = try stream(input,out,limit,progress)
    try out.synchronize()
    try out.close()
    guard try digest(url) == h else { throw problem("Verification failed for " + url.lastPathComponent) }
    return Piece(name:url.lastPathComponent,bytes:n,sha256:h)
}
func unused(_ u:URL) throws { if fm.fileExists(atPath:u.path) { throw problem(u.lastPathComponent + " already exists. Choose another folder.") } }
func transfer(_ src:URL,_ dest:URL,_ override:Int64?,_ playable:Bool,_ report:Report) throws -> URL {
    let v = try volume(dest)
    guard v.known || override != nil else { throw problem("Choose a part-size limit for this filesystem.") }
    let limit = min(v.limit ?? Int64.max, override ?? Int64.max)
    let n = try size(src)
    guard limit > 0, n <= v.free else { throw problem("The destination needs more free space.") }
    let single = n <= limit
    let name = src.lastPathComponent
    let final = dest.appendingPathComponent(single ? name : name + (playable ? " - playable parts" : " - split"))
    try unused(final)
    return try stage(dest) { staging in
        let result = staging.appendingPathComponent("result")
        if !single { try fm.createDirectory(at:result,withIntermediateDirectories:false) }
        if !single && playable {
            try movies(src,result,limit,report)
        } else {
            let input = try FileHandle(forReadingFrom:src)
            defer { try? input.close() }
            var total:Int64 = 0
            var parts:[Piece] = []
            repeat {
                let u = single ? result : result.appendingPathComponent(String(format:"part-%05d.bin",parts.count+1))
                let p = try writePiece(input,u,min(limit,n-total)) { written in
                    report("Copying " + pretty(total+written) + " of " + pretty(n))
                }
                guard p.bytes > 0 || n == 0 else { throw problem("The source file changed during transfer.") }
                total += p.bytes
                parts.append(p)
            } while total < n
            guard try size(src) == n else { throw problem("The source file changed during transfer.") }
            if !single {
                let manifest = Manifest(version:1,filename:name,bytes:n,parts:parts)
                try JSONEncoder().encode(manifest).write(to:result.appendingPathComponent("Restore.drivesplit"))
            }
        }
        try fm.moveItem(at:result,to:final)
        return final
    }
}
func restore(_ file:URL,_ dest:URL,_ report:Report) throws -> URL {
    let m = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:file))
    let v = try volume(dest)
    guard m.version == 1, safeName(m.filename), !m.parts.isEmpty, m.bytes >= 0 else { throw problem("Invalid restore manifest.") }
    guard m.bytes <= (v.limit ?? Int64.max), m.bytes <= v.free else { throw problem("Choose a destination with enough space that supports the full file size.") }
    let final = dest.appendingPathComponent(m.filename)
    try unused(final)
    return try stage(dest) { staging in
        let u = staging.appendingPathComponent("result")
        let out = try output(u)
        defer { try? out.close() }
        var total:Int64 = 0
        for (i,p) in m.parts.enumerated() {
            guard p.name == String(format:"part-%05d.bin",i+1), p.bytes > 0, p.bytes <= m.bytes-total else { throw problem("Invalid part information.") }
            let part = file.deletingLastPathComponent().appendingPathComponent(p.name)
            guard try size(part) == p.bytes else { throw problem("Wrong size for " + p.name) }
            let input = try FileHandle(forReadingFrom:part)
            defer { try? input.close() }
            report("Restoring part " + String(i+1) + " of " + String(m.parts.count))
            let (n,h) = try stream(input,out,p.bytes) { _ in }
            guard n == p.bytes, h == p.sha256 else { throw problem("Damaged part: " + p.name) }
            total += n
        }
        guard total == m.bytes else { throw problem("Incomplete set of parts.") }
        try out.synchronize()
        try out.close()
        try fm.moveItem(at:u,to:final)
        return final
    }
}
func executable(_ name:String) throws -> URL {
    for dir in ["/opt/homebrew/bin","/usr/local/bin"] {
        let url = URL(fileURLWithPath:dir).appendingPathComponent(name)
        if fm.isExecutableFile(atPath:url.path) { return url }
    }
    throw problem("Playable movies require FFmpeg and ffprobe. Install FFmpeg or select restorable parts.")
}
func run(_ name:String,_ args:[String],_ log:URL) throws -> String {
    let p = Process()
    p.executableURL = try executable(name)
    p.arguments = args
    let h = try output(log)
    defer { try? h.close() }
    p.standardOutput = h
    p.standardError = h
    try p.run()
    p.waitUntilExit()
    try h.close()
    let msg = (try? String(contentsOf:log,encoding:.utf8)) ?? ""
    guard p.terminationStatus == 0 else { throw problem(name + " could not process this file. Choose restorable parts to preserve it exactly. " + String(msg.prefix(300))) }
    return msg
}
func movies(_ src:URL,_ dest:URL,_ limit:Int64,_ report:Report) throws {
    try stage(fm.temporaryDirectory) { tmp in
        let log = tmp.appendingPathComponent("media.log")
        let info = try run("ffprobe",["-v","error","-show_entries","format=duration","-of","csv=p=0",src.path],log)
        let bytes = try size(src)
        guard let duration = Double(info.trimmingCharacters(in:.whitespacesAndNewlines)), duration.isFinite, duration > 0 else { throw problem("Cannot read movie duration. Choose restorable parts.") }
        guard try volume(tmp).free > bytes else { throw problem("Playable parts need temporary space on your Mac about the size of the movie. Choose restorable parts or free up space.") }
        var seconds = max(1,duration / ceil(Double(bytes)/Double(limit)) * 0.95)
        while true {
            let success = try stage(tmp) { batch -> Bool in
                report("Splitting movie at keyframes…")
                _ = try run("ffmpeg",["-nostdin","-v","error","-i",src.path,"-map","0","-c","copy","-map_chapters","-1","-f","segment","-segment_time",String(seconds),"-segment_start_number","1","-reset_timestamps","1",batch.appendingPathComponent("Part %05d.mkv").path],log)
                let parts = try fm.contentsOfDirectory(at:batch,includingPropertiesForKeys:nil).sorted { $0.path < $1.path }
                guard !parts.isEmpty else { throw problem("No playable segments produced.") }
                for part in parts { if try size(part) > limit { return false } }
                for (i,part) in parts.enumerated() {
                    report("Copying and verifying movie part " + String(i+1) + " of " + String(parts.count))
                    let target = dest.appendingPathComponent(part.lastPathComponent)
                    let input = try FileHandle(forReadingFrom:part)
                    defer { try? input.close() }
                    _ = try writePiece(input,target,try size(part)) { _ in }
                }
                return true
            }
            if success { break }
            if seconds <= 1 { throw problem("A movie segment exceeds this limit. Choose restorable parts.") }
            seconds = max(1,seconds/2)
        }
    }
}

func transferAndRestore(_ source: URL, to destination: URL, limit: Int64?,
                        restoreTo target: URL, report: Report) throws -> URL {
    let bytes = try size(source)
    let transferVolume = try volume(destination)
    if bytes <= min(limit ?? .max, transferVolume.limit ?? .max) {
        return try transfer(source, destination, limit, false, report)
    }
    let restoreVolume = try volume(target)
    guard bytes <= (restoreVolume.limit ?? .max) else {
        throw problem("The restored file exceeds this drive’s single-file limit. Choose another restore destination.")
    }
    let transferID = try fm.attributesOfFileSystem(forPath: destination.path)[.systemNumber] as? NSNumber
    let restoreID = try fm.attributesOfFileSystem(forPath: target.path)[.systemNumber] as? NSNumber
    let sharedVolume = transferID != nil && transferID == restoreID
    guard bytes <= restoreVolume.free, !sharedVolume || bytes <= restoreVolume.free / 2 else {
        throw problem("Choose a restore destination with more space. The parts and the restored file must fit during assembly.")
    }
    guard fm.isWritableFile(atPath: target.path) else { throw problem("Choose a writable restore destination.") }
    try unused(target.appendingPathComponent(source.lastPathComponent))
    let pieces = try transfer(source, destination, limit, false, report)
    let restored: URL
    do {
        restored = try restore(pieces.appendingPathComponent("Restore.drivesplit"), target, report)
    } catch {
        throw problem("Transfer finished. Parts are saved in " + pieces.path + ". Retry from Restore. " + error.localizedDescription)
    }
    if destination.resolvingSymlinksInPath().standardizedFileURL.path == target.resolvingSymlinksInPath().standardizedFileURL.path {
        // Remove only the files this transfer created, after the original is restored.
        let manifestURL = pieces.appendingPathComponent("Restore.drivesplit")
        do {
            let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
            for part in manifest.parts where safeName(part.name) {
                try fm.removeItem(at: pieces.appendingPathComponent(part.name))
            }
            try fm.removeItem(at: manifestURL)
            _ = rmdir(pieces.path)
        } catch {
            throw problem("Restored " + restored.path + ". Some temporary parts remain in " + pieces.path)
        }
    }
    return restored
}
