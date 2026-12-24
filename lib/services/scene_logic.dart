import 'dart:math' as math;

/// Logik "Kesan Sekitar" (v2): gabung objek + tulisan, pilih halangan,
/// bina ayat panduan dan tentukan BILA app patut bercakap.
///
/// Fail ini Dart tulen (tiada kamera, tiada plugin) supaya boleh diuji
/// dengan unit test: test/scene_logic_test.dart

/// Lebih daripada ini = "banyak tulisan" (nota, buku) -> cadang Baca semua.
const int kLongTextWords = 14;

/// Halangan di laluan, ikut keutamaan (yang paling bahaya dahulu).
const List<String> kHazards = ['stairs', 'drain', 'rock', 'pole'];

String _positionOf(double cx) {
  if (cx < 0.33) return 'kiri';
  if (cx < 0.66) return 'tengah';
  return 'kanan';
}

// ============================== DATA ==============================
/// Satu objek yang dikesan. Koordinat 0..1 relatif kepada frame tegak.
class SceneObject {
  final String label; // kunci model, contoh 'door'
  final double confidence;
  final double left, top, right, bottom;

  const SceneObject({
    required this.label,
    required this.confidence,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  double get width => right - left;
  double get area => (right - left) * (bottom - top);
  String get position => _positionOf((left + right) / 2);

  /// Titik (x, y) berada dalam kotak objek ini (dengan sedikit kelonggaran).
  bool contains(double x, double y) =>
      x >= left - 0.02 && x <= right + 0.02 && y >= top - 0.02 && y <= bottom + 0.02;
}

/// Satu baris tulisan. Koordinat 0..1 relatif kepada frame tegak.
class LiveTextLine {
  final String text;
  final double left, top, right, bottom;

  const LiveTextLine(this.text, this.left, this.top, this.right, this.bottom);

  double get cx => (left + right) / 2;
  double get cy => (top + bottom) / 2;
  double get height => bottom - top;

  LiveTextLine withText(String t) => LiveTextLine(t, left, top, right, bottom);
}

/// Tulisan yang sekumpulan: pada satu objek, atau tiada objek (owner null).
class TextGroup {
  final SceneObject? owner;
  final String text;
  final String position;
  const TextGroup(this.owner, this.text, this.position);
}

/// Satu ayat untuk disebut. [content] = tulisan sebenar (mungkin English),
/// diasingkan supaya boleh dibaca dengan suara bahasa yang betul.
class Speech {
  final String lead;
  final String? content;
  final String tail;
  final bool urgent;
  const Speech(this.lead, {this.content, this.tail = '', this.urgent = false});

  String get full {
    final c = content;
    return [
      if (lead.isNotEmpty) lead,
      if (c != null) RegExp(r'[.!?]$').hasMatch(c) ? c : '$c.',
      if (tail.isNotEmpty) tail,
    ].join(' ');
  }
}

// ============================ TEKS ============================
/// Kemaskan teks OCR. "BILIK" -> "Bilik" supaya TTS tak eja huruf demi huruf.
/// Singkatan pendek (LRT, WC) dikekalkan.
String tidyText(String s) {
  final words = s.replaceAll(RegExp(r'\s+'), ' ').trim().split(' ');
  return words
      .map((w) => w.length > 3 && RegExp(r'^[A-Z]+$').hasMatch(w)
          ? w[0] + w.substring(1).toLowerCase()
          : w)
      .join(' ');
}

/// Tapis bunyi OCR (corak dinding, bayang) yang bukan tulisan sebenar.
bool looksLikeText(String s) {
  final compact = s.replaceAll(RegExp(r'\s'), '');
  final alnum = compact.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
  if (alnum.length < 2 || alnum.length / compact.length < 0.7) return false;
  if (RegExp(r'(.)\1{3,}').hasMatch(alnum.toLowerCase())) return false; // "IIIII"
  for (final w in s.split(RegExp(r'\s+'))) {
    // perkataan panjang tanpa vokal = bunyi
    if (w.length >= 5 && RegExp(r'^[A-Za-z]+$').hasMatch(w) && !RegExp(r'[aeiouAEIOU]').hasMatch(w)) {
      return false;
    }
  }
  return true;
}

String normText(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

String _digits(String s) => s.replaceAll(RegExp(r'[^0-9]'), '');

/// Tulisan yang sama walaupun OCR silap satu dua huruf.
/// Nombor MESTI sama: "Bilik 203" bukan "Bilik 204".
bool sameText(String a, String b) {
  final na = normText(a), nb = normText(b);
  if (na == nb) return true;
  if (na.isEmpty || nb.isEmpty) return false;
  if (_digits(na) != _digits(nb)) return false;
  return 1 - _levenshtein(na, nb) / math.max(na.length, nb.length) >= 0.8;
}

int _levenshtein(String a, String b) {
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

/// Gabung baris, buang yang berulang. Pintu berkembar dengan dua papan
/// "EXIT" disebut sekali sahaja.
String _joinUnique(List<LiveTextLine> lines) {
  final seen = <String>{};
  return lines.where((l) => seen.add(normText(l.text))).map((l) => l.text).join(' ');
}

int wordCount(String s) => s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

/// Susun baris ikut cara membaca: atas -> bawah, kiri -> kanan.
List<LiveTextLine> readingOrder(List<LiveTextLine> lines) {
  final sorted = [...lines]..sort((a, b) => a.cy.compareTo(b.cy));
  final rows = <List<LiveTextLine>>[];
  for (final l in sorted) {
    if (rows.isNotEmpty && (l.cy - rows.last.first.cy).abs() < rows.last.first.height * 0.5) {
      rows.last.add(l);
    } else {
      rows.add([l]);
    }
  }
  return [
    for (final r in rows) ...(r..sort((a, b) => a.left.compareTo(b.left))),
  ];
}

class _Track {
  LiveTextLine line;
  int hits = 1;
  int misses = 0;
  _Track(this.line);
}

/// Tulisan mesti dibaca SAMA sekurang-kurangnya 2 kali sebelum diterima,
/// dan dilupakan selepas 2 kali tak nampak.
class TextStabilizer {
  final List<_Track> _tracks = [];

  void reset() => _tracks.clear();

  List<LiveTextLine> update(List<LiveTextLine> read) {
    final before = [..._tracks];
    final matched = <_Track>{};
    for (final line in read) {
      _Track? hit;
      for (final tr in before) {
        if (!matched.contains(tr) && sameText(tr.line.text, line.text)) {
          hit = tr;
          break;
        }
      }
      if (hit != null) {
        matched.add(hit);
        hit.hits++;
        hit.misses = 0;
        hit.line = line.withText(hit.line.text); // kedudukan baru, teks asal
      } else {
        _tracks.add(_Track(line));
      }
    }
    for (final tr in before) {
      if (!matched.contains(tr)) tr.misses++;
    }
    _tracks.removeWhere((tr) => tr.misses > 1);

    // Dua bacaan di tempat yang sama ("203" / "2O3"): simpan yang lebih kerap.
    final confirmed = _tracks.where((tr) => tr.hits >= 2).toList()
      ..sort((a, b) => b.hits.compareTo(a.hits));
    final kept = <LiveTextLine>[];
    for (final tr in confirmed) {
      final l = tr.line;
      final overlaps = kept.any((k) =>
          l.cx >= k.left && l.cx <= k.right && l.cy >= k.top && l.cy <= k.bottom);
      if (!overlaps) kept.add(l);
    }
    return readingOrder(kept);
  }
}

// ============================== SCENE ==============================
class Scene {
  /// Semua objek (untuk lukis kotak).
  final List<SceneObject> allObjects;

  /// Maksimum 3 objek untuk disebut, disusun kiri -> kanan.
  final List<SceneObject> objects;

  /// Halangan paling bahaya di hadapan (null jika tiada).
  final SceneObject? hazard;
  final List<LiveTextLine> lines;
  final List<TextGroup> texts;
  final bool isLongText;
  final bool tooFar;

  const Scene({
    required this.allObjects,
    required this.objects,
    required this.hazard,
    required this.lines,
    required this.texts,
    required this.isLongText,
    required this.tooFar,
  });

  const Scene.empty()
      : allObjects = const [],
        objects = const [],
        hazard = null,
        lines = const [],
        texts = const [],
        isLongText = false,
        tooFar = false;

  bool get isEmpty => objects.isEmpty && texts.isEmpty;

  factory Scene.build(List<SceneObject> all, List<LiveTextLine> rawLines, {bool tooFar = false}) {
    final lines = readingOrder(rawLines);

    // ---- objek untuk disebut: unik, keyakinan tertinggi, maksimum 3 ----
    final byConf = [...all]..sort((a, b) => b.confidence.compareTo(a.confidence));
    final seen = <String>{};
    final top = <SceneObject>[];
    for (final o in byConf) {
      if (seen.add('${o.label}@${o.position}')) top.add(o);
      if (top.length == 3) break;
    }
    const order = {'kiri': 0, 'tengah': 1, 'kanan': 2};
    top.sort((a, b) => order[a.position]!.compareTo(order[b.position]!));

    // ---- halangan: di tengah laluan, atau cukup besar dalam gambar ----
    SceneObject? hazard;
    for (final h in kHazards) {
      for (final o in byConf) {
        if (o.label == h && (o.position == 'tengah' || o.width >= 0.45)) {
          hazard = o;
          break;
        }
      }
      if (hazard != null) break;
    }

    // ---- tulisan: cari objek TERKECIL yang mengandungi tulisan itu ----
    final byOwner = <SceneObject?, List<LiveTextLine>>{};
    for (final l in lines) {
      SceneObject? owner;
      for (final o in all) {
        if (o.contains(l.cx, l.cy) && (owner == null || o.area < owner.area)) owner = o;
      }
      byOwner.putIfAbsent(owner, () => []).add(l);
    }
    final texts = <TextGroup>[
      for (final e in byOwner.entries)
        TextGroup(
          e.key,
          _joinUnique(e.value),
          e.key?.position ??
              _positionOf(e.value.map((l) => l.cx).reduce((a, b) => a + b) / e.value.length),
        ),
    ];
    final words = lines.fold<int>(0, (n, l) => n + wordCount(l.text));

    return Scene(
      allObjects: all,
      objects: top,
      hazard: hazard,
      lines: lines,
      texts: texts,
      isLongText: words > kLongTextWords,
      tooFar: tooFar && lines.isEmpty,
    );
  }

  // ---------------------------- AYAT ----------------------------
  static String _pos(String pos, bool bm) {
    if (bm) {
      return switch (pos) { 'kiri' => 'di sebelah kiri', 'kanan' => 'di sebelah kanan', _ => 'di hadapan' };
    }
    return switch (pos) { 'kiri' => 'on your left', 'kanan' => 'on your right', _ => 'ahead' };
  }

  static String _low(String n) => n == 'TV' ? n : n.toLowerCase();
  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  /// Panduan ringkas selepas halangan dikesan.
  /// Sengaja TIDAK menyuruh pengguna ke kiri/kanan: model tak boleh
  /// sahkan bahagian tepi itu selamat.
  static String guidance(String label, bool bm) => switch (label) {
        'stairs' || 'drain' => bm ? 'Berhenti. Periksa langkah anda.' : 'Stop. Check your step.',
        'rock' => bm ? 'Perlahan. Berhati-hati melangkah.' : 'Slow down. Step carefully.',
        _ => bm ? 'Perlahankan langkah.' : 'Slow down.',
      };

  /// "Kerusi di sebelah kiri. Meja dan laptop di hadapan."
  String objectsSentence(bool bm, String Function(String) nameOf) {
    final groups = <String, List<String>>{};
    for (final o in objects) {
      groups.putIfAbsent(o.position, () => []).add(_low(nameOf(o.label)));
    }
    return groups.entries
        .map((e) => _cap('${e.value.join(bm ? ' dan ' : ' and ')} ${_pos(e.key, bm)}.'))
        .join(' ');
  }

  /// Ayat untuk tulisan sahaja (null jika tiada tulisan).
  Speech? textSpeech(bool bm, String Function(String) nameOf) {
    if (texts.isEmpty) return null;
    if (isLongText) {
      return Speech(
        bm ? 'Banyak tulisan di hadapan. Bermula dengan:' : 'A lot of text ahead. It starts with:',
        content: lines.first.text,
        tail: bm ? 'Tekan Baca semua.' : 'Press Read all.',
      );
    }
    final g = texts.first;
    final owner = g.owner;
    final String lead;
    if (owner == null) {
      lead = bm ? 'Ada tulisan ${_pos(g.position, bm)}:' : 'There is text ${_pos(g.position, bm)}:';
    } else if (objects.length <= 1) {
      lead = bm ? 'Tertulis:' : 'It says:';
    } else {
      final n = _low(nameOf(owner.label));
      lead = bm ? 'Pada $n tertulis:' : 'The $n says:';
    }
    return Speech(lead, content: g.text);
  }

  /// Ayat penuh: halangan > objek + tulisan.
  Speech? speech(bool bm, String Function(String) nameOf) {
    final h = hazard;
    if (h != null) {
      final n = _low(nameOf(h.label));
      return Speech(
        bm ? 'Awas, $n ${_pos('tengah', bm)}.' : 'Careful, $n ${_pos('tengah', bm)}.',
        tail: guidance(h.label, bm),
        urgent: true,
      );
    }
    final ts = textSpeech(bm, nameOf);
    if (objects.isEmpty) return ts;
    final s = objectsSentence(bm, nameOf);
    if (ts == null) return Speech(s);
    return Speech('$s ${ts.lead}', content: ts.content, tail: ts.tail);
  }

  String get objectKey => objects.map((o) => '${o.label}@${o.position}').join('|');

  /// Teks panjang: satu kunci tetap, supaya app tak berulang bila baris berubah.
  String get textKey => texts.isEmpty ? '' : (isLongText ? 'PANJANG' : normText(texts.first.text));
}

// ========================= BILA NAK BERCAKAP =========================
/// Elak app bercakap tanpa henti:
/// - objek mesti stabil 2 frame
/// - objek/tulisan yang sama hanya diulang selepas 10 saat
/// - tulisan yang muncul kemudian disebut SENDIRI (objek tak diulang)
/// - halangan boleh menyampuk, dan diulang setiap 6 saat
class SpeechPlanner {
  static const int stableFrames = 2;
  static const int minGapMs = 1500;
  static const int repeatMs = 10000;
  static const int hazardRepeatMs = 6000;
  static const int forgetMs = 1500;
  static const int stuckMs = 8000;

  String _pendingKey = '';
  int _pendingCount = 0;
  String _spokenObjects = '';
  int _spokenAt = -1000000;
  int _emptySince = -1;
  String _lastHazard = '';
  int _hazardAt = -1000000;
  final Map<String, int> _textAt = {};

  /// Sebut semula semuanya (contoh: suara baru dihidupkan).
  void reset() {
    _pendingKey = '';
    _pendingCount = 0;
    _spokenObjects = '';
    _spokenAt = -1000000;
    _emptySince = -1;
    _lastHazard = '';
    _hazardAt = -1000000;
    _textAt.clear();
  }

  Speech? next(Scene s, int now, {required bool speaking, required bool bm, required String Function(String) nameOf}) {
    if (s.isEmpty) {
      _pendingKey = '';
      _pendingCount = 0;
      if (_emptySince < 0) _emptySince = now;
      if (now - _emptySince > forgetMs) _spokenObjects = '';
      return null;
    }
    _emptySince = -1;

    final h = s.hazard;
    final key = h != null ? 'HALANGAN:${h.label}' : s.objectKey;
    if (key == _pendingKey) {
      _pendingCount++;
    } else {
      _pendingKey = key;
      _pendingCount = 1;
    }
    if (_pendingCount < stableFrames) return null;

    // ---- halangan: boleh menyampuk ----
    if (h != null) {
      if (h.label == _lastHazard && now - _hazardAt < hazardRepeatMs) return null;
      _lastHazard = h.label;
      _hazardAt = now;
      _spokenAt = now;
      _spokenObjects = ''; // selepas halangan, sebut semula sekeliling
      return s.speech(bm, nameOf);
    }

    if (speaking && now - _spokenAt < stuckMs) return null;
    if (now - _spokenAt < minGapMs) return null;

    final tk = s.textKey;
    final textDue = tk.isNotEmpty && now - (_textAt[tk] ?? -1000000) >= repeatMs;
    final objectsNew = s.objects.isNotEmpty && key != _spokenObjects;
    final objectsDue = s.objects.isNotEmpty && now - _spokenAt >= repeatMs;

    if (objectsNew || objectsDue) {
      _spokenObjects = key;
      _spokenAt = now;
      if (!textDue) return Speech(s.objectsSentence(bm, nameOf));
      _markText(tk, now);
      return s.speech(bm, nameOf);
    }
    if (textDue) {
      _spokenAt = now;
      _markText(tk, now);
      return s.textSpeech(bm, nameOf);
    }
    return null;
  }

  void _markText(String key, int now) {
    _textAt.removeWhere((_, at) => now - at > 60000);
    _textAt[key] = now;
  }
}
