import Foundation

/// 이 Mac의 IPv4 주소 전부.
func localIPv4Addresses() -> [String] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return [] }
    defer { freeifaddrs(list) }
    return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { entry in
        guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                          NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
    }
}

/// 이 Mac의 실주소(루프백·링크 로컬이 아닌 IPv4) 전부. 원격 관리자 페이지 테스트가 이 주소에 빈 포트로 잠깐 연다.
func localRealIPv4Addresses() -> [String] {
    localIPv4Addresses().filter { $0 != "127.0.0.1" && !$0.hasPrefix("169.254.") }
}
