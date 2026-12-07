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

/// 실주소가 있는 인터페이스. 넷마스크는 `ifconfig`가 찍은 값이다(도구가 getifaddrs로 넷마스크를 바르게 읽는지
/// 따로 확인하려고).
struct RealInterface {
    let name: String
    let address: String
    /// 넷마스크의 접두사 길이(예: 255.255.255.0이면 24).
    let prefixLength: Int

    /// `other`가 이 인터페이스의 서브넷에 드는가.
    func contains(_ other: String) -> Bool {
        let mask: UInt32 = prefixLength == 0 ? 0 : ~0 << (32 - prefixLength)
        return Self.value(of: address) & mask == Self.value(of: other) & mask
    }

    private static func value(of address: String) -> UInt32 {
        var raw = in_addr()
        inet_pton(AF_INET, address, &raw)
        return UInt32(bigEndian: raw.s_addr)
    }
}

/// 이 Mac의 실주소(루프백·링크 로컬이 아닌 IPv4)가 있는 인터페이스 전부. `ifconfig`가 찍은 순서다.
func localRealIPv4Interfaces() -> [RealInterface] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
    let output = Pipe()
    process.standardOutput = output
    guard (try? process.run()) != nil else { return [] }
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()

    // "en1: flags=…" 줄 아래에 "\tinet 192.168.0.59 netmask 0xffffff00 broadcast …"
    var name = ""
    var interfaces: [RealInterface] = []
    for line in text.split(separator: "\n") {
        guard line.hasPrefix("\t") else {
            name = String(line.prefix { $0 != ":" })
            continue
        }
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count >= 4, words[0] == "inet", words[2] == "netmask",
              let mask = UInt32(words[3].dropFirst(2), radix: 16)
        else { continue }
        let address = words[1]
        guard address != "127.0.0.1", !address.hasPrefix("169.254.") else { continue }
        interfaces.append(RealInterface(name: name, address: address, prefixLength: mask.nonzeroBitCount))
    }
    return interfaces
}
