import Network

/// IPv4 서브넷(예: `192.168.0.0/24`). 관리자 페이지가 요청의 원격 주소를 거를 때 쓴다.
public struct IPv4Subnet: Sendable, Equatable, CustomStringConvertible {
    /// 네트워크 주소와 넷마스크(호스트 바이트 순서). 네트워크 주소는 마스크 밖 비트를 지운 값이다.
    private let network: UInt32
    private let mask: UInt32

    /// 이 Mac 자신(`127.0.0.1/32`).
    public static let loopback = IPv4Subnet("127.0.0.1/32")!

    /// `"10.0.0.0/8"` 모양. 주소나 접두사 길이(0~32)가 틀리면 nil.
    public init?(_ cidr: String) {
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let address = IPv4Address(String(parts[0])),
              let length = Int(parts[1]), (0...32).contains(length)
        else { return nil }
        let mask: UInt32 = length == 0 ? 0 : ~0 << (32 - length)
        self.init(address: Self.value(of: address), mask: mask)
    }

    /// 인터페이스의 주소와 넷마스크에서(`getifaddrs`의 `ifa_addr`·`ifa_netmask`).
    public init(address: IPv4Address, netmask: IPv4Address) {
        self.init(address: Self.value(of: address), mask: Self.value(of: netmask))
    }

    private init(address: UInt32, mask: UInt32) {
        network = address & mask
        self.mask = mask
    }

    public func contains(_ address: IPv4Address) -> Bool {
        Self.value(of: address) & mask == network
    }

    public var description: String {
        let octets = (0..<4).map { String(network >> (24 - 8 * $0) & 0xff) }
        return "\(octets.joined(separator: "."))/\(mask.nonzeroBitCount)"
    }

    /// `IPv4Address.rawValue`(4바이트, 네트워크 바이트 순서)를 정수로.
    private static func value(of address: IPv4Address) -> UInt32 {
        address.rawValue.reduce(0) { $0 << 8 | UInt32($1) }
    }
}
