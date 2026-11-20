import Network

/// 관리자 페이지에 누가 어떤 이름으로 들어올 수 있는지. 요청마다 다시 읽어 Wi‑Fi 주소가 바뀌어도 따라간다.
struct AdminAccess: Sendable {
    /// 요청의 원격 주소가 들어야 하는 서브넷(기본은 127.0.0.1뿐).
    let subnets: @Sendable () -> [IPv4Subnet]
    /// 원격 관리자 페이지 주소를 읽는다. 원격 모드가 아니면 nil.
    let remoteHost: (@Sendable () throws -> String)?

    /// 브라우저가 이 페이지를 늘 부를 수 있는 이름.
    private static let localHosts: Set<String> = ["127.0.0.1", "localhost"]

    /// 연결의 원격 주소가 허용 서브넷 중 하나에 드는가. IPv4가 아니면(nil) 거절한다.
    func allows(_ address: IPv4Address?) -> Bool {
        guard let address else { return false }
        return subnets().contains { $0.contains(address) }
    }

    /// `Host`로 받는 이름. 다른 이름(DNS 리바인딩)으로 온 요청은 받지 않는다.
    /// 원격 모드면 지금 Wi‑Fi 주소를 더한다.
    func allowedHosts() -> Set<String> {
        guard let remote = try? remoteHost?() else { return Self.localHosts }
        return Self.localHosts.union([remote])
    }
}
