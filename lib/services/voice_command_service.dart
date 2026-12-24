import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'app_settings.dart';

/// Arahan yang app faham.
enum VoiceAction {
  detect, // buka Kesan Sekitar
  scan, // buka Imbas Teks
  profile, // buka Profil
  history, // buka Sejarah
  help, // senarai arahan
  langBm, // tukar ke Bahasa Melayu
  langEn, // tukar ke English
  faster, // suara lebih laju
  slower, // suara lebih perlahan
  repeat, // ulang ayat terakhir
  time, // sebut masa sekarang
  unknown, // tak faham
  cancelled, // pengguna tekan Batal / tutup (tiada tindakan)
}

/// Keputusan satu kali mendengar.
class VoiceResult {
  final VoiceAction action;
  final String words; // ayat utama yang didengar
  final int latencyMs; // masa dari mula dengar -> keputusan akhir
  final String matchedBy; // 'tepat', 'bunyi', 'fuzzy' atau '-' (untuk ujian & log)
  final String heard; // tekaan enjin yang dipadankan (boleh jadi tekaan ke-2/3)
  const VoiceResult(this.action, this.words, this.latencyMs,
      {this.matchedBy = '-', this.heard = ''});
}

/// Keputusan pengecam arahan.
typedef ParseResult = ({VoiceAction action, String method, String heard});

/// Speech-to-Text + pengecam arahan (BM dan English).
///
/// - Guna enjin pengecaman suara AI dalam telefon (Google).
/// - Arahan BM dan English sentiasa diterima, tak kira bahasa app.
///   Bahasa app cuma tentukan enjin dengar dalam bahasa apa dahulu.
/// - Perkataan yang tersalah dengar (contoh "perlaan", "sejara", "pukol")
///   dikenal pasti secara automatik, tanpa senarai ejaan manual:
///   1) N-best: semua tekaan enjin AI disemak, bukan tekaan pertama sahaja
///   2) Padanan bunyi BM (h senyap, e/a, o/u, huruf berganda)
///   3) Padanan fleksibel (skor persamaan Levenshtein >= 0.8)
class VoiceCommandService {
  VoiceCommandService._();
  static final VoiceCommandService instance = VoiceCommandService._();

  final SpeechToText _stt = SpeechToText();
  bool _ready = false;
  String? _bmLocale;
  String? _enLocale;

  Completer<void>? _done;
  String? _lastError;
  bool _cancelRequested = false;

  /// Berapa lama app tunggu pengguna MULA bercakap (ubah di sini sahaja).
  static const Duration kWaitForSpeech = Duration(seconds: 10);

  /// Senyap selama ini SELEPAS pengguna bercakap = arahan tamat.
  static const Duration kEndSilence = Duration(seconds: 2);

  /// Mula enjin (minta kebenaran mikrofon kali pertama).
  /// false = tiada kebenaran / telefon tiada enjin suara.
  Future<bool> init() async {
    if (_ready) return true;
    try {
      _ready = await _stt.initialize(
        onStatus: _onStatus,
        onError: _onError,
        debugLogging: false,
      );
      if (_ready) {
        final locales = await _stt.locales();
        String? find(String prefix) {
          for (final l in locales) {
            if (l.localeId.toLowerCase().startsWith(prefix)) return l.localeId;
          }
          return null;
        }

        // Senarai telefon selalunya hanya bahasa yang dimuat turun, jadi BM
        // tiada dalam senarai walaupun Google boleh dengar BM (perlu internet).
        // Minta BM juga; kalau gagal, listen() guna enjin asal telefon.
        final bmListed = find('ms');
        _bmLocale = bmListed ?? 'ms_MY';
        _enLocale = find('en_us') ?? find('en-us') ?? find('en');
        debugPrint('🎤 STT sedia. BM=$_bmLocale (dalam senarai telefon: ${bmListed != null}) '
            'EN=$_enLocale');
      }
    } catch (e) {
      debugPrint('⚠️ STT init: $e');
      _ready = false;
    }
    return _ready;
  }

  bool get isListening => _stt.isListening;

  /// Dengar satu arahan. [onPartial] = perkataan semasa (untuk dipapar).
  /// Pulang null jika tiada suara langsung / dibatalkan.
  Future<VoiceResult?> listen({void Function(String words)? onPartial}) async {
    if (!await init()) return null;
    final sw = Stopwatch()..start();
    var words = '';
    var alternates = <String>[];
    var finished = false;
    _cancelRequested = false;

    final bm = AppSettings.instance.isBm;
    var useBm = bm; // jadi false kalau enjin BM tak dapat digunakan

    // Android boleh tutup mic sendiri selepas beberapa saat senyap.
    // Kalau pengguna belum bercakap dan masa tunggu masih ada, mic dibuka
    // semula (paling banyak 3 kali).
    for (var attempt = 0; attempt < 3; attempt++) {
      final remaining = kWaitForSpeech - sw.elapsed;
      if (remaining < const Duration(seconds: 1)) break;

      _lastError = null;
      final done = Completer<void>();
      _done = done;
      var heardSomething = false;

      await _stt.listen(
        onResult: (SpeechRecognitionResult r) {
          words = r.recognizedWords;
          // N-best: simpan semua tekaan enjin (tekaan terbaik dahulu)
          alternates = r.alternates
              .map((a) => a.recognizedWords)
              .where((s) => s.trim().isNotEmpty)
              .toList();
          onPartial?.call(words);
          if (words.trim().isNotEmpty && !heardSomething) {
            heardSomething = true;
            // dah mula bercakap: tunggu senyap pendek sahaja
            try {
              _stt.changePauseFor(kEndSilence);
            } catch (_) {}
          }
          if (r.finalResult) {
            finished = true;
            if (!done.isCompleted) done.complete();
          }
        },
        listenOptions: SpeechListenOptions(
          localeId: bm ? (useBm ? _bmLocale : null) : _enLocale,
          listenFor: remaining + const Duration(seconds: 6),
          pauseFor: remaining,
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.confirmation, // ayat pendek
        ),
      );

      // tunggu keputusan akhir, ralat, atau tamat masa
      await done.future.timeout(remaining + const Duration(seconds: 8), onTimeout: () {});
      if (_stt.isListening) await _stt.stop();

      if (_cancelRequested || words.trim().isNotEmpty) break;
      // Ralat lain (contoh: internet) tidak akan selesai dengan cuba semula
      const silence = {'error_speech_timeout', 'error_no_match'};
      if (_lastError != null && !silence.contains(_lastError)) {
        // Enjin BM gagal (contoh: tiada internet): cuba enjin asal telefon
        if (!useBm) break;
        debugPrint('⚠️ Enjin BM gagal ($_lastError), guna enjin asal telefon.');
        useBm = false;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (_cancelRequested) break;
    }
    sw.stop();

    if (words.trim().isEmpty) {
      debugPrint('🎤 Tiada suara ($_lastError)');
      return null;
    }
    final heardList = [words, ...alternates.where((a) => a != words)];
    final p = parseAll(heardList);
    debugPrint('🎤 [${bm ? (useBm ? 'BM' : 'asal') : 'EN'}] "$words" (tekaan: $heardList) -> ${p.action} '
        'via ${p.method} "${p.heard}", ${sw.elapsedMilliseconds} ms, final=$finished');
    return VoiceResult(p.action, words, sw.elapsedMilliseconds,
        matchedBy: p.method, heard: p.heard);
  }

  Future<void> cancel() async {
    _cancelRequested = true;
    try {
      await _stt.cancel();
    } catch (_) {}
    _complete();
  }

  void _onStatus(String status) {
    // 'done' / 'notListening' = enjin berhenti mendengar
    if (status == 'done' || status == 'notListening') {
      // simpan sesi semasa, supaya tak tersalah tutup sesi seterusnya
      final d = _done;
      Future.delayed(const Duration(milliseconds: 300), () {
        if (d != null && !d.isCompleted) d.complete();
      });
    }
  }

  void _onError(SpeechRecognitionError e) {
    _lastError = e.errorMsg;
    _complete();
  }

  void _complete() {
    final d = _done;
    if (d != null && !d.isCompleted) d.complete();
  }

  // ======================== PENGECAM ARAHAN ========================
  // Susunan penting: yang lebih spesifik disemak dahulu.
  // Senarai ni cuma ejaan BETUL. Ejaan tersalah dengar dikenal pasti
  // oleh padanan bunyi + padanan fleksibel di bawah.
  static const List<(VoiceAction, List<String>)> _rules = [
    (VoiceAction.langEn, ['bahasa inggeris', 'bahasa english', 'english', 'inggeris']),
    (VoiceAction.langBm, ['bahasa melayu', 'bahasa malaysia', 'malay', 'melayu']),
    (VoiceAction.faster, ['laju', 'cepat', 'faster', 'speed up']),
    (VoiceAction.slower, ['perlahan', 'pelan', 'lambat', 'slower', 'slow down']),
    (VoiceAction.detect, ['kesan sekitar', 'sekitar', 'surroundings', 'kesan objek', 'objek', 'object', 'detect', 'kesan', 'apa depan', 'apa di depan']),
    (VoiceAction.scan, ['imbas teks', 'imbas', 'teks', 'text', 'scan', 'baca', 'read']),
    (VoiceAction.history, ['sejarah', 'sir jara', 'history', 'rekod']),
    (VoiceAction.profile, ['profil', 'profile', 'tetapan', 'setting', 'settings']),
    (VoiceAction.time, ['pukul berapa', 'jam berapa', 'masa', 'what time', 'time']),
    (VoiceAction.repeat, ['ulang', 'repeat', 'again']),
    (VoiceAction.help, ['bantuan', 'tolong', 'help', 'arahan', 'command']),
  ];

  /// Perkataan pendek yang terlalu mirip perkataan lain (pelan / papan):
  /// padanan tepat dan bunyi sahaja, tiada padanan fleksibel.
  static const Set<String> _noFuzzy = {'pelan'};

  /// Skor minimum padanan fleksibel (1.0 = sama sepenuhnya).
  static const double fuzzyThreshold = 0.8;

  /// Satu ayat sahaja (dikekalkan untuk kod lama & unit test).
  static VoiceAction parse(String words) => parseAll([words]).action;

  /// Semak semua tekaan enjin (N-best). Tiga peringkat:
  /// 1) tepat, 2) bunyi BM, 3) fuzzy. Peringkat lebih tinggi menang.
  static ParseResult parseAll(List<String> hypotheses) {
    final cleaned = hypotheses.map(_clean).where((s) => s.isNotEmpty).toList();

    // 1) Padanan tepat
    for (final w in cleaned) {
      final padded = ' $w ';
      for (final (action, keys) in _rules) {
        for (final k in keys) {
          if (padded.contains(' $k ')) return (action: action, method: 'tepat', heard: w);
        }
      }
    }

    // 2) Padanan bunyi BM
    for (final w in cleaned) {
      final padded = ' ${_phonPhrase(w)} ';
      for (final (action, keys) in _rules) {
        for (final k in keys) {
          final pk = _phonPhrase(k);
          if (pk.replaceAll(' ', '').length < 4) continue; // perkataan pendek: tepat sahaja
          if (padded.contains(' $pk ')) return (action: action, method: 'bunyi', heard: w);
        }
      }
    }

    // 3) Padanan fleksibel (skor persamaan)
    double bestScore = 0;
    int bestRule = 1 << 30;
    VoiceAction? bestAction;
    String bestHeard = '';
    for (final w in cleaned) {
      final toks = w.split(' ').map(_phon).where((t) => t.isNotEmpty).toList();
      final candidates = <String>{};
      for (var n = 1; n <= 3; n++) {
        for (var i = 0; i + n <= toks.length; i++) {
          candidates.add(toks.sublist(i, i + n).join());
        }
      }
      for (var ri = 0; ri < _rules.length; ri++) {
        final (action, keys) = _rules[ri];
        for (final k in keys) {
          if (_noFuzzy.contains(k)) continue;
          final pk = _phonPhrase(k).replaceAll(' ', '');
          if (pk.length < 5) continue; // perkataan pendek: elak salah faham
          for (final c in candidates) {
            final score = similarity(c, pk);
            final sameStart = c[0] == pk[0];
            if (score >= fuzzyThreshold && (sameStart || pk.length >= 8)) {
              if (score > bestScore || (score == bestScore && ri < bestRule)) {
                bestScore = score;
                bestRule = ri;
                bestAction = action;
                bestHeard = w;
              }
            }
          }
        }
      }
    }
    if (bestAction != null) {
      return (action: bestAction, method: 'fuzzy', heard: bestHeard);
    }
    return (action: VoiceAction.unknown, method: '-', heard: cleaned.isEmpty ? '' : cleaned.first);
  }

  /// Huruf kecil, buang tanda baca, satu ruang sahaja.
  static String _clean(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Padanan bunyi BM untuk satu perkataan.
  static String _phon(String word) {
    var t = word
        .replaceAll('sy', 's')
        .replaceAll('kh', 'k')
        .replaceAll('h', '') // h senyap: perlahan -> perlaan, sejarah -> sejara
        .replaceAll('e', 'a') // e pepet: perlahan / parlahan
        .replaceAll('o', 'u') // pukol / pukul
        .replaceAll('q', 'k')
        .replaceAll('v', 'f')
        .replaceAll('z', 's');
    return t.replaceAllMapped(RegExp(r'(.)\1+'), (m) => m[1]!); // huruf berganda
  }

  static String _phonPhrase(String s) => s.split(' ').map(_phon).join(' ');

  /// Skor persamaan 0.0 hingga 1.0 (1 - jarak Levenshtein / panjang).
  static double similarity(String a, String b) {
    if (a.isEmpty && b.isEmpty) return 1;
    final d = _levenshtein(a, b);
    return 1 - d / math.max(a.length, b.length);
  }

  static int _levenshtein(String a, String b) {
    var prev = List<int>.generate(b.length + 1, (j) => j);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0);
      cur[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        cur[j] = math.min(math.min(prev[j] + 1, cur[j - 1] + 1), prev[j - 1] + cost);
      }
      prev = cur;
    }
    return prev[b.length];
  }
}