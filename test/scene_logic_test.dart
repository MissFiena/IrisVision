import 'package:flutter_test/flutter_test.dart';
import 'package:irisvision/services/scene_logic.dart';

const _bm = {'door': 'Pintu', 'stairs': 'Tangga', 'pole': 'Tiang', 'chair': 'Kerusi', 'drain': 'Longkang'};
String name(String l) => _bm[l] ?? l;

SceneObject obj(String label, {double l = 0.35, double t = 0.2, double r = 0.65, double b = 0.8, double c = 0.8}) =>
    SceneObject(label: label, confidence: c, left: l, top: t, right: r, bottom: b);

LiveTextLine line(String s, {double l = 0.4, double t = 0.3, double r = 0.6, double b = 0.35}) =>
    LiveTextLine(s, l, t, r, b);

void main() {
  group('Teks OCR', () {
    test('huruf besar dikemaskan, singkatan dikekalkan', () {
      expect(tidyText('BILIK  203'), 'Bilik 203');
      expect(tidyText('LRT KELANA'), 'LRT Kelana');
    });
    test('nombor bilik berbeza BUKAN teks yang sama', () {
      expect(sameText('Bilik 203', 'Bilik 204'), isFalse);
      expect(sameText('Bilik 203', 'bilik 203'), isTrue);
      expect(sameText('Perpustakaan', 'Perpustakaam'), isTrue);
    });
    test('tapis bunyi OCR', () {
      expect(looksLikeText('IIIIII'), isFalse);
      expect(looksLikeText('- . |'), isFalse);
      expect(looksLikeText('Platform 1'), isTrue);
    });
  });

  group('TextStabilizer', () {
    test('perlu 2 bacaan sebelum diterima', () {
      final s = TextStabilizer();
      expect(s.update([line('Bilik 203')]), isEmpty);
      expect(s.update([line('Bilik 203')]).single.text, 'Bilik 203');
    });
    test('tukar pintu: 203 hilang, 204 diterima', () {
      final s = TextStabilizer();
      for (var i = 0; i < 4; i++) {
        s.update([line('Bilik 203')]);
      }
      s.update([line('Bilik 204')]);
      expect(s.update([line('Bilik 204')]).single.text, 'Bilik 204');
    });
    test('hilang sekejap (1 bacaan) masih diingat', () {
      final s = TextStabilizer()
        ..update([line('Tandas')])
        ..update([line('Tandas')]);
      expect(s.update([]).single.text, 'Tandas');
      expect(s.update([]), isEmpty);
    });
  });

  group('Ayat', () {
    String? say(Scene s) => s.speech(true, name)?.full;

    test('objek ada tulisan', () {
      final s = Scene.build([obj('door')], [line('Bilik', t: 0.30, b: 0.33), line('203', t: 0.34, b: 0.40)]);
      expect(say(s), 'Pintu di hadapan. Tertulis: Bilik 203.');
    });
    test('tulisan sahaja', () {
      expect(say(Scene.build([], [line('Platform 1')])), 'Ada tulisan di hadapan: Platform 1.');
    });
    test('dua objek: sebut tulisan pada objek mana', () {
      final s = Scene.build(
          [obj('chair', l: 0.0, r: 0.2), obj('door', l: 0.4, r: 0.6)], [line('Bilik 203', l: 0.45, r: 0.55)]);
      expect(say(s), 'Kerusi di sebelah kiri. Pintu di hadapan. Pada pintu tertulis: Bilik 203.');
    });
    test('halangan mengatasi tulisan', () {
      final s = Scene.build([obj('stairs')], [line('Keluar')]);
      expect(say(s), 'Awas, tangga di hadapan. Berhenti. Periksa langkah anda.');
    });
    test('halangan di tepi bukan amaran', () {
      final s = Scene.build([obj('pole', l: 0.0, r: 0.1)], []);
      expect(s.hazard, isNull);
      expect(say(s), 'Tiang di sebelah kiri.');
    });
    test('tangga dahulu sebelum tiang', () {
      final s = Scene.build([obj('pole', c: 0.95), obj('stairs', c: 0.4)], []);
      expect(s.hazard!.label, 'stairs');
    });
    test('tulisan berulang disebut sekali', () {
      final s = Scene.build([], [line('Exit', l: 0.2, r: 0.3), line('Exit', l: 0.6, r: 0.7)]);
      expect(say(s), 'Ada tulisan di hadapan: Exit.');
    });
    test('teks panjang', () {
      final s = Scene.build([], [
        line('Nota Kuliah 3', t: 0.1, b: 0.14),
        line('satu dua tiga empat lima enam tujuh', t: 0.2, b: 0.24),
        line('satu dua tiga empat lima enam tujuh', t: 0.3, b: 0.34),
      ]);
      expect(s.isLongText, isTrue);
      expect(say(s), 'Banyak tulisan di hadapan. Bermula dengan: Nota Kuliah 3. Tekan Baca semua.');
    });
  });

  group('SpeechPlanner', () {
    final door = Scene.build([obj('door')], []);
    final doorText = Scene.build([obj('door')], [line('Bilik 203')]);
    final stairs = Scene.build([obj('stairs')], []);
    late SpeechPlanner p;
    String? at(Scene s, int ms, {bool speaking = false}) =>
        p.next(s, ms, speaking: speaking, bm: true, nameOf: name)?.full;
    setUp(() => p = SpeechPlanner());

    test('objek perlu stabil 2 frame, tak diulang terus', () {
      expect(at(door, 0), isNull);
      expect(at(door, 100), 'Pintu di hadapan.');
      expect(at(door, 3000), isNull);
      expect(at(door, 10200), 'Pintu di hadapan.');
    });
    test('tulisan muncul kemudian: sebut tulisan sahaja', () {
      at(door, 0);
      at(door, 100);
      expect(at(doorText, 2000), 'Tertulis: Bilik 203.');
      expect(at(doorText, 4000), isNull);
    });
    test('halangan menyampuk walaupun app sedang bercakap', () {
      at(door, 0);
      at(door, 100);
      expect(at(stairs, 300, speaking: true), isNull);
      expect(at(stairs, 400, speaking: true), startsWith('Awas, tangga'));
      expect(at(stairs, 3000), isNull);
      expect(at(stairs, 6500), startsWith('Awas, tangga'));
    });
  });
}
