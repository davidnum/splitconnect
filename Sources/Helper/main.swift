import Foundation

if CommandLine.arguments.dropFirst().first == HelperConstants.vpncScriptArgument {
    VPNCScriptRunner.run()
}

signal(SIGPIPE, SIG_IGN)
_ = openconnect_init_ssl()
OpenConnect.installLogHandler()
setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1)

let tunnel = TunnelController()
let service = HelperService(tunnel: tunnel)
let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
listener.delegate = service
listener.resume()

var terminationSources: [DispatchSourceSignal] = []
for signalNumber in [SIGTERM, SIGINT] {
    signal(signalNumber, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
    source.setEventHandler {
        tunnel.stop()
        DispatchQueue.global().async {
            for _ in 0..<80 where tunnel.isActive {
                usleep(100_000)
            }
            exit(0)
        }
    }
    source.resume()
    terminationSources.append(source)
}

RunLoop.main.run()
