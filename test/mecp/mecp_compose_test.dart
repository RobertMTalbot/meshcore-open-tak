import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mecp/mecp.dart' as mecp;
import 'package:meshcore_open/mecp/mecp_compose.dart';

void main() {
  test('an SOS with a position decodes as a MAYDAY at that position', () {
    final line = mecpSosLine(
      lat: 47.6062,
      lon: -122.3321,
      callsign: 'Jade T1000',
      note: 'twisted ankle\non the trail',
    );
    expect(
      line,
      'MECP/0/C01 P05 47.6062,-122.3321 ~JADET1000 twisted ankle on the trail',
    );
    final m = mecp.Message.tryParse(line)!;
    expect(m.severity, 0);
    expect(m.codes, ['C01', 'P05']);
    expect(m.gps!.lat, 47.6062);
    expect(m.gps!.lon, -122.3321);
    expect(m.callsign, 'JADET1000');
    expect(m.freetextTail, 'twisted ankle on the trail');
  });

  test('no position, no callsign', () {
    expect(mecpSosLine(callsign: '🏳️‍⚧️'), 'MECP/0/C01');
    expect(mecp.Message.tryParse(mecpSosLine())!.codes, ['C01']);
  });

  test('fits the byte limit without splitting a character', () {
    final line = mecpSosLine(
      lat: 1,
      lon: 2,
      callsign: 'A',
      note: 'é' * 300,
      maxBytes: 120,
    );
    expect(utf8.encode(line).length, lessThanOrEqualTo(120));
    expect(mecp.Message.tryParse(line), isNotNull);
  });

  test('callsigns: letters, digits and slashes, at most 12', () {
    expect(mecpCallsign('oe7abc/p'), 'OE7ABC/P');
    expect(mecpCallsign('A very long callsign'), 'AVERYLONGCAL');
    expect(mecpCallsign('///'), isNull);
  });

  test('the all-clear', () {
    final m = mecp.Message.tryParse(mecpAllClearLine(callsign: 'Jade'))!;
    expect(m.severity, 3);
    expect(m.codes, ['R07']);
    expect(m.callsign, 'JADE');
  });

  test('an SOS note never carries a byte-order mark or line break', () {
    expect(
      mecpSosLine(callsign: 'W0ABC', note: '\uFEFFstuck\u2028here'),
      'MECP/0/C01 ~W0ABC stuck here',
    );
  });

  group('a composed message', () {
    test('has sorted codes, then the values, then the note', () {
      final line = mecpLine(
        severity: 1,
        codes: {'R03', 'C01'},
        lat: 39.7392,
        lon: -104.9903,
        callsign: 'w0abc',
        reference: '#Base Camp',
        pax: 2,
        etaMinutes: 90,
        note: ' north\n side\u00A0gate ',
      )!;
      expect(
        line,
        'MECP/1/C01 R03 39.7392,-104.9903 ~W0ABC #base-camp 2pax 1h30min '
        'north side gate',
      );
      final m = mecp.Message.tryParse(line)!;
      expect(m.severity, 1);
      expect(m.gps!.lat, 39.7392);
      expect(m.callsign, 'W0ABC');
      expect(m.reference, 'base-camp');
      expect(m.pax, 2);
      expect(m.duration, const Duration(minutes: 90));
      expect(m.freetextTail, 'north side gate');
      expect(line, m.encode());
    });

    test('needs a code; everything else is optional', () {
      expect(mecpLine(severity: 0, codes: {}), isNull);
      expect(mecpLine(severity: 3, codes: {'L04'}), 'MECP/3/L04');
    });

    test('an ETA only goes with R03', () {
      expect(
        mecpLine(severity: 2, codes: {'C01'}, etaMinutes: 45),
        'MECP/2/C01',
      );
    });

    test('a note that starts like a code stays a note', () {
      final line = mecpLine(severity: 2, codes: {'T01'}, note: 'M25 closed')!;
      expect(line, 'MECP/2/T01 m25 closed');
      final m = mecp.Message.tryParse(line)!;
      expect(m.codes, ['T01']);
      expect(m.freetextTail, 'm25 closed');
    });

    test('a value written in the note moves to its place', () {
      expect(
        mecpLine(severity: 3, codes: {'S01'}, note: 'bring 5pax'),
        'MECP/3/S01 5pax bring',
      );
    });

    test('a byte-order mark in the note is not sent or made a space', () {
      expect(
        mecpLine(severity: 3, codes: {'L04'}, note: '\uFEFFhut\uFEFFs ok'),
        'MECP/3/L04 huts ok',
      );
    });

    test('is refused over 200 bytes, not cut', () {
      expect(
        () => mecpLine(severity: 3, codes: {'L04'}, note: 'x' * 300),
        throwsA(
          isA<mecp.EncodeException>().having(
            (e) => e.failure,
            'failure',
            mecp.EncodeFailure.tooLong,
          ),
        ),
      );
    });
  });

  test('references: lowercase letters, digits and single hyphens', () {
    expect(mecpReference('Base__camp'), 'base-camp');
    expect(mecpReference('#hut 2'), 'hut-2');
    expect(mecpReference('café'), isNull);
    expect(mecpReference('-'), isNull);
  });
}
