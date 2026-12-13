import Foundation
import Darwin

enum SearchCommandError:Error { case timeout, missingScope, unauthorized, forbidden, failure }

enum SearchProcess {
    static func run(_ path:String,_ args:[String],limit:Int = 8_000_000, seconds:TimeInterval = 18) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath:path)
        process.arguments = args
        process.standardOutput = pipe
        let errors = Pipe()
        process.standardError = errors
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = InstalledTool.path(for:path)
        process.environment = env
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        let streams = [pipe.fileHandleForReading,errors.fileHandleForReading]
        for stream in streams {
            let fd = stream.fileDescriptor
            _ = fcntl(fd,F_SETFL,fcntl(fd,F_GETFL) | O_NONBLOCK)
        }
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier,SIGKILL) }
            for stream in streams { try? stream.close() }
        }
        var buffers = [Data(),Data()], ended = [false,false]
        var bytes = [UInt8](repeating:0,count:32768)
        while !ended.allSatisfy({$0}) || process.isRunning {
            try Task.checkCancellation()
            if ProcessInfo.processInfo.systemUptime >= deadline { throw SearchCommandError.timeout }
            var progressed = false
            for i in streams.indices where !ended[i] {
                let count = Darwin.read(streams[i].fileDescriptor,&bytes,bytes.count)
                if count == 0 { ended[i] = true }
                if count < 0 && errno != EAGAIN && errno != EINTR { throw SearchCommandError.failure }
                if count > 0 {
                    if buffers[i].count + count > limit { throw CocoaError(.fileReadTooLarge) }
                    buffers[i].append(contentsOf:bytes.prefix(count))
                    progressed = true
                }
            }
            if !progressed { Thread.sleep(forTimeInterval:0.015) }
        }
        let result = buffers[0]
        if process.terminationStatus != 0 {
            let message = String(decoding:buffers[1]+result,as:UTF8.self)
            if message.contains("missing_scope") { throw SearchCommandError.missingScope }
            if message.contains("permission denied") || message.contains("forbidden") { throw SearchCommandError.forbidden }
            if message.contains("unauthenticated") || message.contains("login_required") || message.contains("not_configured") || message.contains("token_expired") { throw SearchCommandError.unauthorized }
            throw SearchCommandError.failure
        }
        return result
    }
}
private final class OfficeXML:NSObject,XMLParserDelegate {
    var chunks:[(String,String)] = [], strings:[String] = [], current = "",cell = "",kind = "", textTag = false
    let unit:String, prefix:String, shared:[String]
    init(_ unit:String,_ prefix:String,_ shared:[String]) { self.unit = unit; self.prefix = prefix; self.shared = shared }
    func parser(_ parser:XMLParser,didStartElement elementName:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String] = [:]) {
        let tag = elementName.components(separatedBy:":").last ?? elementName
        if tag == unit { current = ""; cell = attributes["r"] ?? ""; kind = attributes["t"] ?? "" }
        if tag == "t" || tag == "v" { textTag = true }
    }
    func parser(_ parser:XMLParser,foundCharacters string:String) { if textTag { current += string } }
    func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?) {
        let tag = elementName.components(separatedBy:":").last ?? elementName
        if tag == "t" || tag == "v" { textTag = false }
        guard tag == unit else { return }
        if unit == "si" { strings.append(current); return }
        if kind == "s",let i = Int(current),shared.indices.contains(i) { current = shared[i] }
        chunks.append((prefix + (unit == "c" ? cell : "第 \(chunks.count+1) 段"),current))
    }
}
enum SearchOffice {
    static func parts(_ file:URL) throws -> [(String,String)] {
        let archive = file.path
        let list = try SearchProcess.run("/usr/bin/unzip",["-Z1",archive])
        let paths = String(decoding:list,as:UTF8.self).components(separatedBy:"\n")
        func parse(_ path:String,_ unit:String,_ prefix:String,_ shared:[String] = []) throws -> OfficeXML {
            let data = try SearchProcess.run("/usr/bin/unzip",["-p",archive,path])
            let delegate = OfficeXML(unit,prefix,shared), parser = XMLParser(data:data)
            parser.delegate = delegate
            guard parser.parse() else { throw CocoaError(.fileReadCorruptFile) }
            return delegate
        }
        if file.pathExtension.lowercased() == "docx" { return try parse("word/document.xml","p","").chunks }
        let slides = file.pathExtension.lowercased() == "pptx"
        let pattern = slides ? #"^ppt/slides/slide([0-9]+)\.xml$"# : #"^xl/worksheets/sheet([0-9]+)\.xml$"#
        let shared = paths.contains("xl/sharedStrings.xml") ? try parse("xl/sharedStrings.xml","si","").strings : []
        var output:[(String,String)] = []
        for path in paths.filter({$0.range(of:pattern,options:.regularExpression) != nil}).prefix(120) {
            let n = URL(fileURLWithPath:path).deletingPathExtension().lastPathComponent.filter(\.isNumber)
            output += try parse(path,slides ? "p" : "c",slides ? "幻灯片 \(n) · " : "工作表 XML \(n) · ",shared).chunks
        }
        return output
    }
}
