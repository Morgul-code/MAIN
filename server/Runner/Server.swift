import Foundation
import MainStore
import MainDomain

@main enum Server {
    static func main() {
        umask(0o077)
        let args = Array(CommandLine.arguments.dropFirst())
        if args != ["--stdio"] {
            do { try LabServer.run(args); return }
            catch {
                FileHandle.standardError.write(Data("MAINServer · операция стенда не выполнена\n".utf8))
                exit(1)
            }
        }
        let input = FileHandle.standardInput
        let output = FileHandle.standardOutput
        do {
            let bootstrap = try Packet.receive(Bootstrap.self, from: input, timeout: 5000)
            let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            let store = try Repository(directory: root, access: bootstrap)
            while true {
                let request = try Packet.receive(Request.self, from: input)
                try Packet.send(store.handle(request), to: output)
            }
        } catch {
            // EOF is normal when the client exits. Never print data from the channel.
            exit(0)
        }
    }
}
