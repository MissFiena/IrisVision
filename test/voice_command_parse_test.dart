import 'package:flutter_test/flutter_test.dart';
import 'package:irisvision/services/voice_command_service.dart';

void main() {
  group('Arahan tepat', () {
    final cases = {
      'kesan sekitar': VoiceAction.detect,
      'kesan objek': VoiceAction.detect,
      'imbas teks': VoiceAction.scan,
      'sejarah': VoiceAction.history,
      'perlahan': VoiceAction.slower,
      'pelan': VoiceAction.slower,
      'laju': VoiceAction.faster,
      'pukul berapa': VoiceAction.time,
      'bantuan': VoiceAction.help,
      'ulang': VoiceAction.repeat,
      'bahasa inggeris': VoiceAction.langEn,
      'bahasa melayu': VoiceAction.langBm,
    };
    cases.forEach((input, expected) {
      test('"$input"', () => expect(VoiceCommandService.parse(input), expected));
    });
  });

  group('Perkataan BM tersalah dengar (tiada dalam senarai)', () {
    final cases = {
      'perlaan': VoiceAction.slower,
      'parlahan': VoiceAction.slower,
      'perlahn': VoiceAction.slower,
      'sejara': VoiceAction.history,
      'sajarah': VoiceAction.history,
      'pukol berapa': VoiceAction.time,
      'bukol berapa': VoiceAction.time,
      'jam brapa': VoiceAction.time,
      'imbaas': VoiceAction.scan,
      'bantuang': VoiceAction.help,
      'tetapn': VoiceAction.profile,
      'bahasa inggris': VoiceAction.langEn,
    };
    cases.forEach((input, expected) {
      test('"$input"', () => expect(VoiceCommandService.parse(input), expected));
    });
  });

  group('Bukan arahan (mesti unknown)', () {
    const inputs = [
      'hilang', 'selamat pagi', 'makan nasi', 'saya lapar', 'terima kasih',
      'bulan', 'pintu', 'jalan', 'kerusi', 'peralatan', 'balang', 'papan',
    ];
    for (final input in inputs) {
      test('"$input"', () => expect(VoiceCommandService.parse(input), VoiceAction.unknown));
    }
  });

  test('N-best: tekaan pertama salah, tekaan kedua betul', () {
    final r = VoiceCommandService.parseAll(['perla han lah', 'perlahan']);
    expect(r.action, VoiceAction.slower);
    expect(r.method, 'tepat');
  });

  test('Kaedah padanan direkod', () {
    expect(VoiceCommandService.parseAll(['sejarah']).method, 'tepat');
    expect(VoiceCommandService.parseAll(['sejara']).method, 'bunyi');
    expect(VoiceCommandService.parseAll(['bukol berapa']).method, 'fuzzy');
  });
}
