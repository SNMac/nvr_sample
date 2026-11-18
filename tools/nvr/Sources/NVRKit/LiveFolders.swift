import Foundation

/// 켤 때 실시간 출력 폴더(`hls/live/<deviceId>/ch<번호>/`)를 정리한다.
enum LiveFolders {
    /// 오늘 타임라인이 담는 길이(ADR 0004). 마지막 조각이 이보다 오래된 채널은 이어 쓰지 않는다.
    static let keep: TimeInterval = 30 * 60

    /// 마지막 조각이 30분보다 오래된 채널 폴더는 지운다(송출을 시작하면 다시 만든다).
    /// 30분 안이면 남겨 두어 ffmpeg가 목록을 이어 쓴다. 어제 켰던 영상이 오늘 타임라인에 섞이지 않게 한다.
    /// 조각이 하나도 없는 폴더는 섞일 영상이 없으므로 그대로 둔다.
    static func clearStale(liveRoot: URL, now: Date = Date()) {
        let fm = FileManager.default
        for device in subdirectories(of: liveRoot) {
            for channel in subdirectories(of: device) {
                guard let last = lastSegmentDate(in: channel), now.timeIntervalSince(last) > keep else { continue }
                do {
                    try fm.removeItem(at: channel)
                } catch {
                    log("오래된 채널 폴더를 지우지 못했습니다(\(channel.path)): \(error)")
                }
            }
        }
    }

    /// 폴더 안 조각(`.m4s`) 중 가장 늦게 쓴 것의 시각. 목록 파일은 기준으로 삼지 않는다.
    private static func lastSegmentDate(in directory: URL) -> Date? {
        let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        var latest: Date?
        while let file = enumerator?.nextObject() as? URL {
            guard file.pathExtension == "m4s",
                  let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { continue }
            latest = max(latest ?? date, date)
        }
        return latest
    }

    private static func subdirectories(of directory: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
