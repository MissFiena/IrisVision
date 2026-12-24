import 'package:flutter/widgets.dart';
import 'package:flutter/semantics.dart'; // SemanticsService: TalkBack sebut mesej
import 'package:flutter_tts/flutter_tts.dart';
import 'app_settings.dart';
import 'database_service.dart';

enum TextLang { bm, en }

/// Suara (Text-to-Speech) dwibahasa, guna enjin TTS dalam telefon.
///
/// - Setiap blok teks dikesan sendiri sama ada BM atau English, jadi nota
///   yang bercampur bahasa tetap dibaca dengan sebutan yang betul.
/// - Kelajuan ikut tetapan di skrin Profil.
class TtsService {
  TtsService._();
  static final TtsService instance = TtsService._();

  final FlutterTts _tts = FlutterTts();
  bool _ready = false;
  bool _bmAvailable = true;
  int _seq = 0; // ayat terbaru sahaja yang boleh bercakap

  bool _speaking = false;
  String? _lastText;
  TextLang? _lastLang;

  int _interruptions = 0;

  /// true semasa enjin sedang bercakap.
  bool get isSpeaking => _speaking;

  /// Bertambah setiap kali [say] menyampuk. Skrin yang membaca panjang
  /// (contoh: hasil imbasan) guna ini untuk tahu bacaannya dipotong.
  int get interruptions => _interruptions;

  Future<void> init() async {
    if (_ready) return;
    try {
      await _tts.awaitSpeakCompletion(true); // speak() tunggu sampai habis
      final bm = await _tts.isLanguageAvailable('ms-MY');
      _bmAvailable = bm == true;
      if (!_bmAvailable) debugPrint('⚠️ Suara BM (ms-MY) tiada, guna suara English.');
    } catch (e) {
      debugPrint('⚠️ TTS init: $e');
    }
    _ready = true;
  }

  /// Bahasa antara muka (untuk mesej sistem seperti "Tiada teks dijumpai").
  TextLang get uiLang => AppSettings.instance.language.value == VoiceLanguage.bm ? TextLang.bm : TextLang.en;

  /// Baca satu teks. Tunggu sehingga selesai (atau dihentikan dengan [stop]).
  /// [lang] kosong = kesan automatik.
  /// [remember] false = jangan simpan untuk "ulang" (contoh: mesej "tiada apa untuk diulang").
  Future<void> speak(String text, {TextLang? lang, bool remember = true}) async {
    if (text.trim().isEmpty) return;
    await init();
    final l = lang ?? detectLanguage(text);
    if (remember) {
      _lastText = text;
      _lastLang = l;
    }
    final seq = ++_seq;
    await _applyLanguage(l);
    // Profil: 0.5x – 1.5x. Android: 0.5 = kelajuan biasa.
    await _tts.setSpeechRate((AppSettings.instance.speechRate.value * 0.5).clamp(0.2, 1.0));
    if (seq != _seq) return; // ada ayat lebih baru, atau sudah dihentikan
    _speaking = true;
    try {
      await _tts.speak(text);
    } finally {
      _speaking = false;
    }
  }

  /// Sampuk suara semasa, terus cakap ayat baru.
  Future<void> say(String text, {TextLang? lang, bool remember = true}) async {
    _interruptions++;
    await stop();
    await speak(text, lang: lang, remember: remember);
  }

  /// true bila TalkBack (atau pembaca skrin lain) sedang hidup.
  bool get screenReaderOn =>
      WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.accessibleNavigation;

  // ===================== PERATURAN SUARA (TalkBack dahulu) =====================
  //  announce()       mesej sistem (berjaya, ralat, status).
  //                   TalkBack hidup -> TalkBack yang sebut, beratur selepas apa
  //                   yang dia sedang baca. Tak bertindih.
  //  hint()           arahan yang TalkBack SUDAH baca sendiri (dialog, suis,
  //                   snackbar, label skrin). TalkBack hidup -> senyap.
  //  announceScreen() nama skrin bila dibuka. TalkBack hidup -> TalkBack sebut.
  //  speak()/say()    KANDUNGAN sahaja (objek dikesan, teks diimbas, panduan
  //                   yang pengguna minta dengar). Sentiasa suara app.

  /// Mesej sistem dalam bahasa pilihan pengguna.
  Future<void> announce(String bm, String en, {bool remember = true}) async {
    final l = uiLang;
    final text = l == TextLang.bm ? bm : en;
    if (screenReaderOn) {
      if (remember) {
        _lastText = text;
        _lastLang = l;
      }
      await stop(); // hanya satu suara: TalkBack
      // ignore: deprecated_member_use
      await SemanticsService.announce(text, TextDirection.ltr);
      return;
    }
    await say(text, lang: l, remember: remember);
  }

  /// Arahan tambahan untuk pengguna TANPA TalkBack sahaja.
  Future<void> hint(String bm, String en) async {
    if (screenReaderOn) return;
    await announce(bm, en, remember: false);
  }

  /// Pengumuman bila skrin dibuka, supaya pengguna tahu dia di skrin mana.
  /// TalkBack hidup -> TalkBack yang sebut (beratur, tak bertindih).
  /// Senyap jika dimatikan di Profil.
  Future<void> announceScreen(BuildContext context, String bm, String en) async {
    if (!AppSettings.instance.autoAnnounce.value) return;
    await announce(bm, en);
  }

  /// Ulang ayat terakhir.
  Future<void> repeatLast() async {
    final t = _lastText;
    if (t == null) {
      await announce('Tiada apa untuk diulang.', 'Nothing to repeat.', remember: false);
      return;
    }
    if (screenReaderOn) {
      // ignore: deprecated_member_use
      await SemanticsService.announce(t, TextDirection.ltr);
      return;
    }
    await say(t, lang: _lastLang);
  }

  Future<void> stop() async {
    _seq++;
    try {
      await _tts.stop();
    } catch (_) {}
    _speaking = false;
  }

  /// Tetapkan bahasa SETIAP kali sebelum bercakap. Enjin TTS Android kembali ke
  /// bahasa asal telefon bila ia disambung semula, jadi bahasa terakhir
  /// tak boleh dianggap masih sama.
  Future<void> _applyLanguage(TextLang l) async {
    final bm = l == TextLang.bm && _bmAvailable;
    for (final code in bm ? const ['ms-MY'] : const ['en-US', 'en-GB']) {
      final ok = await _tts.setLanguage(code);
      if (ok == 1 || ok == true) return;
      debugPrint('⚠️ Suara $code tiada dalam telefon.');
    }
  }

  // ------------------- pengesanan bahasa ringkas -------------------
  // Kira perkataan biasa BM vs English. Ringan, offline, cukup tepat untuk
  // nota kuliah dan buku teks.
  static const Set<String> _bmWords = {
    'dan', 'yang', 'di', 'ke', 'dari', 'daripada', 'ini', 'itu', 'untuk', 'dengan', 'adalah',
    'ialah', 'pada', 'tidak', 'akan', 'dalam', 'oleh', 'kepada', 'boleh', 'atau', 'juga',
    'saya', 'kami', 'kita', 'anda', 'mereka', 'ada', 'telah', 'sudah', 'sebagai', 'bagi',
    'serta', 'jika', 'kerana', 'tetapi', 'lebih', 'satu', 'dua', 'tiga', 'hari', 'masa',
    'pelajar', 'sila', 'bahawa', 'semua', 'seperti', 'antara', 'iaitu', 'setiap', 'bahagian',
  };
  static const Set<String> _enWords = {
    'the', 'and', 'of', 'to', 'in', 'is', 'are', 'for', 'on', 'with', 'that', 'this', 'it',
    'as', 'be', 'by', 'or', 'from', 'at', 'an', 'was', 'were', 'will', 'can', 'not', 'have',
    'has', 'you', 'we', 'they', 'which', 'what', 'their', 'there', 'these', 'those', 'should',
    'would', 'about', 'into', 'each', 'student', 'students', 'please', 'all', 'between',
  };

  TextLang detectLanguage(String text) {
    final words = text.toLowerCase().split(RegExp(r'[^a-z]+')).where((w) => w.isNotEmpty);
    var bm = 0, en = 0;
    for (final w in words) {
      if (_bmWords.contains(w)) bm++;
      if (_enWords.contains(w)) en++;
    }
    // Istilah akademik (jadual academic_terms): nota kuliah penuh istilah
    // seperti "hipotesis" / "algorithm" yang tiada dalam senarai biasa.
    final db = DatabaseService.instance;
    if (db.isReady) {
      final (aBm, aEn) = db.academicLanguageScore(text);
      bm += aBm;
      en += aEn;
    }
    if (bm == en) return uiLang; // tak pasti -> ikut bahasa pilihan pengguna
    return bm > en ? TextLang.bm : TextLang.en;
  }
}
