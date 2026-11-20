/// 원격 모드(`--remote-admin`): 관리자 페이지를 127.0.0.1에 더해 Wi‑Fi 주소의 같은 포트에도 열고,
/// 허용 서브넷에서 온 요청만 받는다(`tools/README.md` 「보안 원칙」).
public struct RemoteAdminMode: Sendable {
    /// 원격 관리자 페이지를 여는 IPv4 주소를 읽는다(보통 Wi‑Fi 인터페이스의 주소). 영상 서버 주소처럼
    /// `addressCheckInterval`마다 다시 읽어 바뀌면 같은 포트로 다시 열고, 주소가 없으면 원격 쪽만 닫는다.
    /// 지금 주소는 `Host` 허용 목록에도 들어간다.
    public var host: @Sendable () throws -> String
    /// 관리자 페이지(127.0.0.1 쪽 포함)에 들어올 수 있는 원격 주소의 서브넷. 요청마다 부른다(주소가 바뀌어도 따라가게).
    public var allowedSubnets: @Sendable () -> [IPv4Subnet]
    /// 켠 뒤 원격 관리자 페이지 주소가 바뀌면 부른다. 새 `주소:포트`, 주소가 사라져 닫았으면 nil.
    public var onAddressChange: @Sendable (String?) -> Void

    public init(
        host: @escaping @Sendable () throws -> String,
        allowedSubnets: @escaping @Sendable () -> [IPv4Subnet],
        onAddressChange: @escaping @Sendable (String?) -> Void = { _ in }
    ) {
        self.host = host
        self.allowedSubnets = allowedSubnets
        self.onAddressChange = onAddressChange
    }

    /// 인터페이스(예: `en1`)의 주소에 열고, 127.0.0.1과 그 인터페이스의 서브넷에서 온 요청을 받는다.
    /// 주소와 서브넷은 부를 때마다 인터페이스에서 다시 읽는다.
    public static func interface(
        _ name: String, onAddressChange: @escaping @Sendable (String?) -> Void = { _ in }
    ) -> RemoteAdminMode {
        RemoteAdminMode(
            host: { try NetworkInterface.ipv4Address(of: name) },
            allowedSubnets: { [.loopback] + [try? NetworkInterface.ipv4Subnet(of: name)].compactMap { $0 } },
            onAddressChange: onAddressChange)
    }
}
