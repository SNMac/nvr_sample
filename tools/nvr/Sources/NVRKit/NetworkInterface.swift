import Foundation

public enum NetworkInterface {
    /// 인터페이스(예: `en1`)의 IPv4 주소. 없으면 `noIPv4Address`.
    public static func ipv4Address(of name: String) throws -> String {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { throw NVRStartError.noIPv4Address(interface: name) }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = entry.pointee
            guard String(cString: ifa.ifa_name) == name,
                  let addr = ifa.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            return String(decoding: host.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
        }
        throw NVRStartError.noIPv4Address(interface: name)
    }
}
