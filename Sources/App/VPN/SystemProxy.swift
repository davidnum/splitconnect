import CFNetwork
import Foundation

enum SystemProxy {
    static func proxyURL(for gateway: String) -> String? {
        guard let url = URL(string: GatewayAddress.normalized(gateway)),
              let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue()
        else { return nil }
        let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]] ?? []
        for proxy in proxies {
            guard let type = proxy[kCFProxyTypeKey as String] as? String,
                  let host = proxy[kCFProxyHostNameKey as String] as? String, !host.isEmpty
            else { continue }
            let port = (proxy[kCFProxyPortNumberKey as String] as? NSNumber)?.intValue
            let hostPart = host.contains(":") ? "[\(host)]" : host
            let address = port.map { "\(hostPart):\($0)" } ?? hostPart
            if type == kCFProxyTypeHTTPS as String || type == kCFProxyTypeHTTP as String {
                return "http://\(address)"
            }
            if type == kCFProxyTypeSOCKS as String {
                return "socks5://\(address)"
            }
        }
        return nil
    }
}
