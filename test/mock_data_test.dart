import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// 모의 데이터가 기능명세의 규칙을 지키는지 확인한다.
// devices.json: docs/spec/01-시작-장치.md, timeline.json: 02-플레이어.md,
// alarms.json: 03-알림-알람.md, 시각: 00-공통.md F-공통-02.

Map<String, dynamic> _read(String name) =>
    jsonDecode(File('assets/mock/$name').readAsStringSync())
        as Map<String, dynamic>;

/// 모의 시각을 비교할 수 있는 초로 바꾼다. 날이 다르면 86400초씩 다르다.
int _at(int dayOffset, String time) {
  final [h, m, s] = time.split(':').map(int.parse).toList();
  return dayOffset * 86400 + h * 3600 + m * 60 + s;
}

int _seconds(Map<String, dynamic> at) =>
    _at(at['dayOffset'] as int, at['time'] as String);

/// 장치와 채널 번호로 만든 채널 이름. 지난 날 VOD URL의 경로 조각과 같은 모양이다.
String _channel(Object? deviceId, Object? no) => '$deviceId/ch$no';

typedef _Segment = ({String channel, int from, int to, String type});

/// [from]~[to]가 빈틈없이 [segments] 안에 들어가는지. 끝이 맞닿은 구간은 이어진 것으로 본다.
/// [segments]는 시작 시각 순서여야 한다.
bool _covers(List<_Segment> segments, int from, int to) {
  var cursor = from;
  for (final segment in segments) {
    if (segment.from <= cursor && segment.to > cursor) cursor = segment.to;
    if (cursor >= to) return true;
  }
  return false;
}

// 지난 날 VOD 구간: 채널마다 어제 14시, 3일 전 9시, 5일 전 22시부터 10분
// (02-플레이어, tools/README 「지난 날 VOD」). folder는 Mac mini의 VOD 폴더 이름이다.
final _vodWindows = [
  (from: _at(-1, '14:00:00'), to: _at(-1, '14:10:00'), folder: 'd1-1400'),
  (from: _at(-3, '09:00:00'), to: _at(-3, '09:10:00'), folder: 'd3-0900'),
  (from: _at(-5, '22:00:00'), to: _at(-5, '22:10:00'), folder: 'd5-2200'),
];

// 알람 유형 → 녹화 유형(03-알림-알람 표).
const _recordingTypeOf = {
  'motion': 'motion',
  'lineCross': 'vca',
  'intrusion': 'vca',
  'alarmInput': 'alarm',
};

void main() {
  final devices = _read('devices.json');
  final timeline = _read('timeline.json');
  final alarms = (_read('alarms.json')['alarms'] as List)
      .cast<Map<String, dynamic>>();

  final onlineChannels = [
    for (final device in devices['devices'] as List)
      for (final channel in device['channels'] as List)
        if (channel['online'] == true) _channel(device['id'], channel['no']),
  ];
  final vods = [
    for (final item in (timeline['vods'] as List).cast<Map<String, dynamic>>())
      (
        channel: _channel(item['deviceId'], item['channel']),
        from: _seconds(item['from'] as Map<String, dynamic>),
        to: _seconds(item['to'] as Map<String, dynamic>),
        url: item['url'] as String,
      ),
  ];
  final segments = [
    for (final item
        in (timeline['segments'] as List).cast<Map<String, dynamic>>())
      (
        channel: _channel(item['deviceId'], item['channel']),
        from: _seconds(item['from'] as Map<String, dynamic>),
        to: _seconds(item['to'] as Map<String, dynamic>),
        type: item['type'] as String,
      ),
  ];

  /// 한 채널의 구간을 시작 시각 순서로.
  List<_Segment> segmentsOf(String channel) =>
      segments.where((s) => s.channel == channel).toList()
        ..sort((a, b) => a.from.compareTo(b.from));

  test('켜진 채널은 nvr-2 CH4를 뺀 7개다', () {
    expect(onlineChannels, [
      'nvr-1/ch1',
      'nvr-1/ch2',
      'nvr-1/ch3',
      'nvr-1/ch4',
      'nvr-2/ch1',
      'nvr-2/ch2',
      'nvr-2/ch3',
    ]);
  });

  group('timeline.json', () {
    test('VOD는 켜진 채널마다 세 구간이고 Mac mini의 VOD 경로를 가리킨다', () {
      final expected = {
        for (final channel in onlineChannels)
          for (final w in _vodWindows)
            (
              channel: channel,
              from: w.from,
              to: w.to,
              url: 'http://{host}/vod/$channel/${w.folder}/master.m3u8',
            ),
      };
      expect(vods, hasLength(21));
      expect(vods.toSet(), expected);
    });

    test('녹화 유형은 normal, motion, vca, alarm 가운데 하나다', () {
      for (final s in segments) {
        expect(
          ['normal', 'motion', 'vca', 'alarm'],
          contains(s.type),
          reason: '$s',
        );
      }
    });

    test('구간은 그 채널 VOD 안에 있고, 겹치지 않고, 20초 이상이다', () {
      for (final s in segments) {
        expect(
          vods.any(
            (v) => v.channel == s.channel && v.from <= s.from && s.to <= v.to,
          ),
          isTrue,
          reason: 'VOD 밖의 구간: $s',
        );
        expect(s.to - s.from, greaterThanOrEqualTo(20), reason: '짧은 구간: $s');
      }
      for (final channel in onlineChannels) {
        final spans = segmentsOf(channel);
        for (var i = 1; i < spans.length; i++) {
          expect(
            spans[i].from,
            greaterThanOrEqualTo(spans[i - 1].to),
            reason: '겹치는 구간: ${spans[i - 1]}, ${spans[i]}',
          );
        }
      }
    });

    test('VOD마다 구간이 VOD의 시작에서 시작해 끝에서 끝난다', () {
      for (final vod in vods) {
        final inside = segmentsOf(vod.channel)
            .where((s) => vod.from <= s.from && s.to <= vod.to)
            .toList();
        expect(inside, isNotEmpty, reason: '구간이 없는 VOD: $vod');
        expect(inside.first.from, vod.from, reason: '$vod');
        expect(inside.last.to, vod.to, reason: '$vod');
      }
    });

    test('4분할에서 nvr-1 CH1 타일만 "영상 없음"이 되는 시각이 어제 VOD에 있다', () {
      final yesterday = _vodWindows.first;
      final ch1 = segmentsOf('nvr-1/ch1');
      final gaps = [
        for (var i = 1; i < ch1.length; i++)
          if (ch1[i].from > ch1[i - 1].to)
            (from: ch1[i - 1].to, to: ch1[i].from),
      ].where((gap) => yesterday.from < gap.from && gap.to < yesterday.to);
      expect(
        gaps.any(
          (gap) => [
            'nvr-1/ch2',
            'nvr-1/ch3',
            'nvr-1/ch4',
          ].every((other) => _covers(segmentsOf(other), gap.from, gap.to)),
        ),
        isTrue,
      );
    });
  });

  group('alarms.json', () {
    // 스펙의 "15개 안팎"을 12~18개로 읽는다.
    test('15개 안팎이고 id가 겹치지 않는다', () {
      expect(alarms.length, inInclusiveRange(12, 18));
      expect(alarms.map((a) => a['id']).toSet(), hasLength(alarms.length));
    });

    test('읽지 않은 알람은 2개다', () {
      expect(alarms.where((a) => a['read'] == false), hasLength(2));
      expect(alarms.every((a) => a['read'] is bool), isTrue);
    });

    test('두 장치, 네 알람 유형, 세 VOD 날짜가 모두 나온다', () {
      expect(alarms.map((a) => a['deviceId']).toSet(), {'nvr-1', 'nvr-2'});
      expect(
        alarms.map((a) => a['type']).toSet(),
        _recordingTypeOf.keys.toSet(),
      );
      expect(alarms.map((a) => (a['at'] as Map)['dayOffset']).toSet(), {
        -1,
        -3,
        -5,
      });
    });

    test('알람은 알맞은 녹화 유형의 구간 안에 있고, 앞뒤 10초에 영상이 있다', () {
      for (final alarm in alarms) {
        final channel = _channel(alarm['deviceId'], alarm['channel']);
        final at = _seconds(alarm['at'] as Map<String, dynamic>);
        final spans = segmentsOf(channel);
        final containing = spans.where((s) => s.from <= at && at < s.to);
        expect(containing, hasLength(1), reason: '구간 밖의 알람: ${alarm['id']}');
        expect(
          containing.single.type,
          _recordingTypeOf[alarm['type']],
          reason: '녹화 유형이 맞지 않는 알람: ${alarm['id']}',
        );
        // 미리보기는 알람 10초 전부터 10초 뒤까지 재생한다(F-알람-04).
        expect(
          _covers(spans, at - 10, at + 10),
          isTrue,
          reason: '앞뒤 10초에 영상이 없는 알람: ${alarm['id']}',
        );
      }
    });

    test('normal이 아닌 구간마다 그 안에 모의 알람이 하나 있다', () {
      for (final s in segments.where((s) => s.type != 'normal')) {
        final inside = alarms.where((alarm) {
          final at = _seconds(alarm['at'] as Map<String, dynamic>);
          return _channel(alarm['deviceId'], alarm['channel']) == s.channel &&
              s.from <= at &&
              at < s.to;
        });
        expect(inside, hasLength(1), reason: '알람 수가 맞지 않는 구간: $s');
      }
    });
  });
}
