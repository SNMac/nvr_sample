import Foundation

/// 관리자 페이지 폼이 보내는 `application/x-www-form-urlencoded` 본문.
enum HTTPForm {
    /// 이름 → 값. `+`는 공백으로 바꾸고 퍼센트 인코딩을 푼다. 같은 이름이 여럿이면 마지막 값을 쓴다.
    static func decode(_ body: Data) -> [String: String] {
        var fields: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            fields[decode(parts[0])] = parts.count > 1 ? decode(parts[1]) : ""
        }
        return fields
    }

    private static func decode(_ text: Substring) -> String {
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
    }
}
