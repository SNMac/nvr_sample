import Foundation
import Testing

@testable import Runner

struct RunnerTests {

  @Test func 기기_토큰_줄은_바이트마다_두_자리_16진수다() {
    let deviceToken = Data([0x00, 0x0f, 0xa1, 0xff])

    #expect(deviceTokenLine(deviceToken) == "APNs 기기 토큰: 000fa1ff")
  }

}
