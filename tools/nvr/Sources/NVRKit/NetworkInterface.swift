import Foundation
import Network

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

    /// 인터페이스의 IPv4 서브넷(주소와 넷마스크). 없으면 `noIPv4Address`.
    public static func ipv4Subnet(of name: String) throws -> IPv4Subnet {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { throw NVRStartError.noIPv4Address(interface: name) }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = entry.pointee
            guard String(cString: ifa.ifa_name) == name,
                  let addr = ifa.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET), let mask = ifa.ifa_netmask,
                  let address = ipv4(addr), let netmask = ipv4(mask)
            else { continue }
            return IPv4Subnet(address: address, netmask: netmask)
        }
        throw NVRStartError.noIPv4Address(interface: name)
    }

    /// `sockaddr_in`의 주소 4바이트(네트워크 바이트 순서 그대로). 넷마스크는 `sa_len`이 짧게 와서
    /// (예: /8이면 5바이트) 그 뒤 바이트를 믿을 수 없으므로 `sa_len` 안의 바이트만 읽고 나머지는 0으로 둔다.
    private static func ipv4(_ address: UnsafeMutablePointer<sockaddr>) -> IPv4Address? {
        let offset = MemoryLayout<sockaddr_in>.offset(of: \.sin_addr)!
        let count = Int(address.pointee.sa_len) - offset
        let raw = UnsafeRawPointer(address)
        let bytes = (0..<4).map { $0 < count ? raw.load(fromByteOffset: offset + $0, as: UInt8.self) : 0 }
        return IPv4Address(Data(bytes))
    }
}
