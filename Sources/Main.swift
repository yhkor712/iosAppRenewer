import Foundation

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--check") {
            guard args.count > i + 1 else { exit(2) }
            exit(Engine.renew(appID: args[i + 1], trigger: .connected))
        }
        if let i = args.firstIndex(of: "--renew"), args.count > i + 1 {
            exit(Engine.renew(appID: args[i + 1], trigger: args.contains("--scheduled") ? .scheduled : .manual))
        }
        AppRenewApp.main()
    }
}
