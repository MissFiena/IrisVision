import 'dart:ui' show Size;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'scene_logic.dart';

/// Cari tulisan terus daripada frame kamera (skrin Kesan Sekitar).
///
/// - Guna Google ML Kit yang sama dengan Imbas Teks. Offline.
/// - Tiada gambar disimpan: frame hanya dalam memori.
/// - Tidak jalan setiap frame, supaya kesan objek tak jadi perlahan.
class LiveTextService {
  /// Rehat antara dua bacaan. Naikkan (contoh 1200) jika telefon perlahan.
  static const int gapMs = 700;

  /// Tulisan lebih kecil daripada ini (pecahan tinggi frame) diabaikan.
  static const double minLineHeight = 0.018;

  final TextRecognizer _recognizer = TextRecognizer(script: TextRecognitionScript.latin);
  final TextStabilizer _stabilizer = TextStabilizer();

  bool _busy = false;
  bool _closing = false;
  int _nextAt = 0;

  /// null = dilangkau (sibuk / belum masanya / ralat). Senarai kosong = tiada tulisan.
  Future<List<LiveTextLine>?> process(CameraImage image, int rotationDegrees) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_busy || _closing || now < _nextAt || image.planes.length < 3) return null;
    _busy = true;
    try {
      final rot = ((rotationDegrees % 360) + 360) % 360;
      final input = InputImage.fromBytes(
        bytes: _toNv21(image),
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: InputImageRotationValue.fromRawValue(rot) ?? InputImageRotation.rotation90deg,
          format: InputImageFormat.nv21,
          bytesPerRow: image.width,
        ),
      );
      final recognized = await _recognizer.processImage(input);
      if (_closing) return null;

      // ML Kit pulangkan koordinat dalam gambar yang SUDAH ditegakkan
      final swap = rot == 90 || rot == 270;
      final w = (swap ? image.height : image.width).toDouble();
      final h = (swap ? image.width : image.height).toDouble();

      final lines = <LiveTextLine>[];
      for (final b in recognized.blocks) {
        for (final l in b.lines) {
          final text = tidyText(l.text);
          final box = l.boundingBox;
          if (!looksLikeText(text) || box.height / h < minLineHeight) continue;
          lines.add(LiveTextLine(
            text,
            (box.left / w).clamp(0.0, 1.0).toDouble(),
            (box.top / h).clamp(0.0, 1.0).toDouble(),
            (box.right / w).clamp(0.0, 1.0).toDouble(),
            (box.bottom / h).clamp(0.0, 1.0).toDouble(),
          ));
        }
      }
      return _stabilizer.update(lines);
    } catch (e) {
      debugPrint('⚠️ Tulisan live: $e');
      return null;
    } finally {
      _nextAt = DateTime.now().millisecondsSinceEpoch + gapMs;
      _busy = false;
      if (_closing) _recognizer.close();
    }
  }

  void reset() => _stabilizer.reset();

  /// Selamat dipanggil walaupun bacaan sedang berjalan.
  void dispose() {
    if (_closing) return;
    _closing = true;
    if (!_busy) _recognizer.close();
  }

  /// YUV_420_888 (3 plane, mungkin ada padding) -> NV21 padat untuk ML Kit.
  static Uint8List _toNv21(CameraImage image) {
    final w = image.width, h = image.height;
    final y = image.planes[0], u = image.planes[1], v = image.planes[2];
    final cw = w ~/ 2, ch = h ~/ 2;
    final out = Uint8List(w * h + cw * ch * 2);

    for (var r = 0; r < h; r++) {
      final src = r * y.bytesPerRow;
      final n = src + w <= y.bytes.length ? w : y.bytes.length - src;
      if (n > 0) out.setRange(r * w, r * w + n, y.bytes, src);
    }

    final ub = u.bytes, vb = v.bytes;
    final step = u.bytesPerPixel ?? 1;
    var p = w * h;
    for (var r = 0; r < ch; r++) {
      var i = r * u.bytesPerRow;
      for (var c = 0; c < cw; c++) {
        out[p++] = i < vb.length ? vb[i] : 128;
        out[p++] = i < ub.length ? ub[i] : 128;
        i += step;
      }
    }
    return out;
  }
}
