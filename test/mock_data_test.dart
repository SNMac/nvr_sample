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
int _seconds(Map<String, dynamic> at) {
  final [h, m, s] = (at['time'] as String).split(':').map(int.parse).toList();
  return (at['dayOffset'] as int) * 86400 + h * 3600 + m * 60 + s;
}

String _channelKey(Map<String, dynamic> item) =>
    '${item['deviceId']}/ch${item['channel']}';

typedef _Span = ({String channel, int from, int to, String type});

_Span _span(Map<String, dynamic> item) => (
  channel: _channelKey(item),
  from: _seconds(item['from'] as Map<String, dynamic>),
  to: _seconds(item['to'] as Map<String, dynamic>),
  type: (item['type'] as String?) ?? '',
);

/// [from]~[to]가 빈틈없이 [spans] 안에 들어가는지. 끝이 맞닿은 구간은 이어진 것으로 본다.
bool _covers(List<_Span> spans, int from, int to) {
  var cursor = from;
  for (final span in spans..sort((a, b) => a.from.compareTo(b.from))) {
    if (span.from <= cursor && span.to > cursor) cursor = span.to;
    if (cursor >= to) return true;
  }
  return false;
}

// 지난 날 VOD: 채널마다 어제 14시, 3일 전 9시, 5일 전 22시부터 10분(02-플레이어, tools/README 「지난 날 VOD」).
const _windows = [
  (dayOffset: -1, from: '14:00:00', to: '14:10:00', folder: 'd1-1400'),
  (dayOffset: -3, from: '09:00:00', to: '09:10:00', folder: 'd3-0900'),
  (dayOffset: -5, from: '22:00:00', to: '22:10:00', folder: 'd5-2200'),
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
        if (channel['online'] == true) '${device['id']}/ch${channel['no']}',
  ];
  final vods = (timeline['vods'] as List).cast<Map<String, dynamic>>();
  final segments = [
    for (final item in timeline['segments'] as List)
      _span(item as Map<String, dynamic>),
  ];
  List<_Span> segmentsOf(String channel) =>
      segments.where((s) => s.channel == channel).toList();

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
          for (final w in _windows)
            (
              channel,
              'http://{host}/vod/$channel/${w.folder}/master.m3u8',
              _seconds({'dayOffset': w.dayOffset, 'time': w.from}),
              _seconds({'dayOffset': w.dayOffset, 'time': w.to}),
            ),
      };
      final actual = {
        for (final vod in vods)
          (
            _channelKey(vod),
            vod['url'],
            _seconds(vod['from'] as Map<String, dynamic>),
            _seconds(vod['to'] as Map<String, dynamic>),
          ),
      };
      expect(vods, hasLength(21));
      expect(actual, expected);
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
      final vodSpans = vods.map(_span).toList();
      for (final s in segments) {
        expect(
          vodSpans.any(
            (v) => v.channel == s.channel && v.from <= s.from && s.to <= v.to,
          ),
          isTrue,
          reason: 'VOD 밖의 구간: $s',
        );
        // 지난 쪽으로 튕기면 구간 끝 10초 전으로 가므로 구간이 그보다 길어야 한다(F-플레이어-06).
        expect(s.to - s.from, greaterThanOrEqualTo(20), reason: '짧은 구간: $s');
      }
      for (final channel in onlineChannels) {
        final spans = segmentsOf(channel)
          ..sort((a, b) => a.from.compareTo(b.from));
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
      for (final vod in vods.map(_span)) {
        final inside =
            segmentsOf(vod.channel)
                .where((s) => vod.from <= s.from && s.to <= vod.to)
                .toList()
              ..sort((a, b) => a.from.compareTo(b.from));
        expect(inside, isNotEmpty, reason: '구간이 없는 VOD: $vod');
        expect(inside.first.from, vod.from, reason: '$vod');
        expect(inside.last.to, vod.to, reason: '$vod');
      }
    });

    test('nvr-1 CH1에만 영상이 없는 시간이 있다(F-플레이어-06 「다른 채널」)', () {
      final ch1 = segmentsOf('nvr-1/ch1')
        ..sort((a, b) => a.from.compareTo(b.from));
      final gaps =
          [
            for (var i = 1; i < ch1.length; i++)
              if (ch1[i].from > ch1[i - 1].to)
                (from: ch1[i - 1].to, to: ch1[i].from),
          ].where(
            (gap) => _windows.any((w) {
              final from = _seconds({'dayOffset': w.dayOffset, 'time': w.from});
              final to = _seconds({'dayOffset': w.dayOffset, 'time': w.to});
              return from < gap.from && gap.to < to;
            }),
          );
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
      expect(
        alarms.map((a) => (a['at'] as Map)['dayOffset']).toSet(),
        _windows.map((w) => w.dayOffset).toSet(),
      );
    });

    test('알람은 알맞은 녹화 유형의 구간 안에 있고, 앞뒤 10초에 영상이 있다', () {
      for (final alarm in alarms) {
        final channel = _channelKey(alarm);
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
  });
}
