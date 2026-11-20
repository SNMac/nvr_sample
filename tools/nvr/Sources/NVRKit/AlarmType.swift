/// 알람 유형. 원시값은 알림 페이로드와 `alarms.json`의 `type` 코드다(기능명세 F-알람-05).
enum AlarmType: String, CaseIterable, Sendable {
    case motion, lineCross, intrusion, alarmInput

    /// 버튼과 알림 제목에 쓰는 이름.
    var name: String {
        switch self {
        case .motion: "모션 감지"
        case .lineCross: "라인 크로스"
        case .intrusion: "침입"
        case .alarmInput: "알람 입력"
        }
    }
}
