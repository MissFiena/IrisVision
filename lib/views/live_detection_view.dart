import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:camera/camera.dart';
import 'package:permission_handler/permission_handler.dart';
import '../services/app_settings.dart';
import '../services/database_service.dart';
import '../services/lang.dart';
import '../services/live_text_service.dart';
import '../services/scene_logic.dart';
import '../services/tflite_service.dart';
import '../services/tts_service.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import 'scan/scan_text_view.dart';

/// Resolusi kamera live. `high` (720p) supaya papan tanda dan nombor bilik
/// cukup jelas untuk OCR. Jika telefon jadi perlahan, tukar ke `medium`.
const ResolutionPreset kLiveResolution = ResolutionPreset.high;

/// true = tunjuk kelajuan (ms) di atas skrin. Hidupkan semasa ujian prestasi.
const bool kShowLatency = true;

/// Kesan Sekitar (v2): objek + tulisan dalam satu skrin.
/// Pengguna tak perlu tahu di hadapannya objek atau tulisan.
class LiveDetectionView extends StatefulWidget {
  const LiveDetectionView({super.key});

  @override
  State<LiveDetectionView> createState() => _LiveDetectionViewState();
}

class _LiveDetectionViewState extends State<LiveDetectionView> with WidgetsBindingObserver {
  CameraController? _cameraController;
  CameraDescription? _camera;
  bool _isCameraInitialized = false;
  bool _permissionDenied = false;
  bool _disposed = false;
  bool _starting = false;
  bool _initializing = false;
  String? _errorMessage;

  final TFLiteService _tfLiteService = TFLiteService();

  // Hanya overlay + teks yang rebuild setiap frame (bukan seluruh skrin) -> kurang lag
  final ValueNotifier<Scene> _scene = ValueNotifier<Scene>(const Scene.empty());
  final ValueNotifier<int> _latency = ValueNotifier<int>(0);

  final LiveTextService _liveText = LiveTextService();
  List<LiveTextLine> _lines = const [];
  bool _covered = false; // skrin lain di atas (Baca semua) -> jangan buka kamera

  bool _isProcessingFrame = false;
  int _lastFrameMs = 0;
  static const int _minFrameGapMs = 100; // had ~10 FPS supaya telefon tak panas
  int _sensorRotation = 90;

  // ============================ SUARA ============================
  final TtsService _tts = TtsService.instance;
  final AppSettings _settings = AppSettings.instance;
  bool _announced = false;
  int _quietUntilMs = 0; // TalkBack: senyap sekejap bila skrin baru dibuka
  final SpeechPlanner _planner = SpeechPlanner();
  int _speechId = 0; // bertambah = batalkan ayat yang sedang disebut
  bool _talking = false;
  Speech? _lastSpeech;
  int _lastTooFarMs = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initializeSystem();
  }

  void _safeSetState(VoidCallback fn) {
    if (mounted && !_disposed) setState(fn);
  }

  // ============================ INIT ============================
  /// [ask] = true: minta kebenaran (pop-up). false: semak status sahaja.
  /// Bila app disambung semula (resumed), JANGAN minta lagi. Jika pengguna sudah
  /// tekan "Don't allow", request() membuka dan menutup skrin sistem -> resumed
  /// lagi -> request() lagi, dan skrin berkelip tanpa henti.
  Future<void> _initializeSystem({bool ask = true}) async {
    // dialog kebenaran pun trigger inactive->resumed, jadi elak init berganda
    if (_initializing || _disposed) return;
    _initializing = true;
    _safeSetState(() {
      _errorMessage = null;
      if (ask) _permissionDenied = false;
    });

    try {
      final cameraStatus = ask ? await Permission.camera.request() : await Permission.camera.status;
      if (!cameraStatus.isGranted) {
        _safeSetState(() => _permissionDenied = true);
        return;
      }
      _safeSetState(() => _permissionDenied = false);

      if (!_tfLiteService.isModelLoaded) {
        await _tfLiteService.loadModel();
      }
      if (!_tfLiteService.isModelLoaded) {
        throw t('Model AI gagal dimuatkan.', 'The AI model failed to load.');
      }

      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw t('Tiada kamera dijumpai pada peranti ini.', 'No camera found on this device.');
      }

      // pilih kamera BELAKANG
      _camera = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      _sensorRotation = _camera!.sensorOrientation;

      await _startCamera();
    } catch (e) {
      debugPrint('❌ Ralat init: $e');
      _safeSetState(() => _errorMessage = '${t('Gagal memulakan kamera.', 'Failed to start the camera.')}\n$e');
    } finally {
      _initializing = false;
    }
  }

  // ======================== CAMERA START / STOP ========================
  Future<void> _startCamera() async {
    final camera = _camera;
    if (camera == null || _starting || _cameraController != null || _disposed || _covered) return;
    _starting = true;

    final controller = CameraController(
      camera,
      kLiveResolution,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.yuv420,
    );
    _cameraController = controller;

    try {
      await controller.initialize();
      if (_disposed || _cameraController != controller) {
        await controller.dispose();
        return;
      }
      await controller.startImageStream(_onFrame);
      _safeSetState(() {
        _isCameraInitialized = true;
        _errorMessage = null;
      });
      if (!_announced && mounted) {
        _announced = true;
        // TalkBack baca skrin dahulu; objek mula disebut selepas itu
        if (_tts.screenReaderOn) _quietUntilMs = DateTime.now().millisecondsSinceEpoch + 4000;
        _tts.announceScreen(
          context,
          'Kesan sekitar. Halakan kamera ke hadapan.',
          'Surroundings. Point the camera ahead.',
        );
      }
    } catch (e) {
      debugPrint('❌ Ralat kamera: $e');
      if (_cameraController == controller) _cameraController = null;
      try {
        await controller.dispose();
      } catch (_) {}
      _safeSetState(() {
        _isCameraInitialized = false;
        _errorMessage =
            '${t('Kamera tidak dapat dibuka. Mungkin sedang digunakan oleh aplikasi lain.', 'The camera could not open. Another app may be using it.')}\n$e';
      });
    } finally {
      _starting = false;
    }
  }

  /// Stop stream DULU, baru dispose -> elak crash bila frame masih diproses
  Future<void> _stopCamera() async {
    final controller = _cameraController;
    _cameraController = null;
    _lines = const [];
    _liveText.reset();
    _planner.reset();
    _safeSetState(() => _isCameraInitialized = false);
    if (controller == null) return;

    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (_) {}
    try {
      await controller.dispose();
    } catch (_) {}
  }

  // ===================== APP MINIMIZE / RESUME =====================
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed || _covered) return;

    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      // app ke background -> lepaskan kamera supaya app lain boleh guna
      _hush();
      _stopCamera();
    } else if (state == AppLifecycleState.resumed) {
      if (_permissionDenied || _camera == null) {
        // user mungkin baru balik dari Tetapan selepas bagi kebenaran
        if (!_initializing && !_starting) _initializeSystem(ask: false);
      } else {
        _startCamera();
      }
    }
  }

  // ============================ FRAMES ============================
  Future<void> _onFrame(CameraImage image) async {
    if (_disposed || _isProcessingFrame) return;

    final int now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastFrameMs < _minFrameGapMs) return;
    _lastFrameMs = now;

    _isProcessingFrame = true;
    unawaited(_readText(image)); // jalan sendiri, tak tunggu
    try {
      final result = await _tfLiteService.processCameraFrame(image, _sensorRotation);
      if (!_disposed && _cameraController != null) {
        _latency.value = result.latencyMs;
        final scene = Scene.build(
          [
            for (final d in result.detections)
              SceneObject(
                label: d.label,
                confidence: d.confidence,
                left: d.left,
                top: d.top,
                right: d.right,
                bottom: d.bottom,
              ),
          ],
          _lines,
          tooFar: result.tooFar,
        );
        _scene.value = scene;
        _maybeSpeak(scene);
      }
    } finally {
      _isProcessingFrame = false;
    }
  }

  Future<void> _readText(CameraImage image) async {
    final lines = await _liveText.process(image, _sensorRotation);
    if (lines != null && !_disposed && _cameraController != null) _lines = lines;
  }

  // ======================== SUARA: LOGIK ========================
  // Bila & apa yang disebut ditentukan oleh SpeechPlanner (scene_logic.dart).
  void _maybeSpeak(Scene s) {
    if (!_settings.speakDetections.value || !_announced) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now < _quietUntilMs) return;
    final speaking = _tts.isSpeaking || _talking;

    final speech = _planner.next(s, now, speaking: speaking, bm: _isBm, nameOf: _name);
    if (speech != null) {
      if (_settings.vibrate.value) {
        speech.urgent ? HapticFeedback.vibrate() : HapticFeedback.mediumImpact();
      }
      unawaited(_say(speech));
      return;
    }
    if (s.isEmpty && s.tooFar && !speaking && now - _lastTooFarMs > 8000) {
      _lastTooFarMs = now;
      _tts.announce('Dekatkan kamera.', 'Move the camera closer.');
    }
  }

  /// Sebut satu ayat. Tulisan dalam bahasa lain dibaca dengan suara bahasa itu.
  Future<void> _say(Speech s) async {
    final id = ++_speechId;
    _lastSpeech = s;
    _talking = true;
    bool cancelled() => _disposed || id != _speechId;
    try {
      if (_tts.isSpeaking) await _tts.stop();
      if (cancelled()) return;
      final ui = _tts.uiLang;
      final content = s.content;
      final contentLang = content == null ? ui : _tts.detectLanguage(content);
      if (content == null || contentLang == ui) {
        await _tts.speak(s.full, lang: ui);
        return;
      }
      await _tts.speak(s.lead, lang: ui);
      if (cancelled()) return;
      await _tts.speak(content, lang: contentLang);
      if (cancelled() || s.tail.isEmpty) return;
      await _tts.speak(s.tail, lang: ui);
    } finally {
      if (id == _speechId) _talking = false;
    }
  }

  /// Hentikan suara serta-merta (termasuk baki ayat).
  void _hush() {
    _speechId++;
    _talking = false;
    _tts.stop();
  }

  void _toggleVoice() {
    final on = !_settings.speakDetections.value;
    _settings.speakDetections.value = on;
    HapticFeedback.selectionClick();
    // TalkBack sudah sebut "on/off" untuk butang ini -> hint sahaja
    if (on) {
      _planner.reset(); // sebut semula apa yang ada di hadapan
      _tts.hint('Suara dihidupkan.', 'Voice on.');
    } else {
      _hush();
      _tts.hint('Suara dimatikan.', 'Voice off.');
    }
  }

  /// Pengguna TalkBack leret ke butang -> hentikan suara objek sekejap
  /// supaya TalkBack sahaja yang bercakap.
  void _quietForTalkBack() {
    _hush();
    _quietUntilMs = DateTime.now().millisecondsSinceEpoch + 3000;
  }

  /// Butang "Dengar semula": apa yang ada sekarang, atau ayat terakhir.
  void _repeat() {
    final s = _scene.value.speech(_isBm, _name) ?? _lastSpeech;
    if (s == null) {
      _tts.announce('Tiada apa untuk diulang.', 'Nothing to repeat.', remember: false);
      return;
    }
    _quietUntilMs = DateTime.now().millisecondsSinceEpoch + 1500;
    unawaited(_say(s));
  }

  /// Butang "Baca semua": buka Imbas Teks dan terus ambil gambar.
  Future<void> _readAll() async {
    if (_covered) return;
    _covered = true;
    _hush();
    await _stopCamera(); // satu kamera sahaja boleh dibuka pada satu masa
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ScanTextView(captureOnOpen: true)),
    );
    _covered = false;
    if (_disposed) return;
    _scene.value = const Scene.empty();
    _announced = false; // umumkan semula nama skrin
    await _startCamera();
  }

  @override
  void dispose() {
    _disposed = true;
    _hush();
    WidgetsBinding.instance.removeObserver(this);
    _stopCamera(); // stop stream dulu, kemudian dispose kamera
    _tfLiteService.dispose(); // tunggu frame semasa siap sebelum tutup model
    _liveText.dispose();
    _scene.dispose();
    _latency.dispose();
    super.dispose();
  }

  // ============================== UI ==============================
  bool get _isBm => _settings.language.value == VoiceLanguage.bm;

  /// Nama untuk kotak, panel dan suara (ikut bahasa pilihan).
  /// Diambil dari jadual SQLite `object_labels` (80 COCO + 10 kampus).
  String _name(String label) => DatabaseService.instance.labelName(label, bm: _isBm);

  @override
  Widget build(BuildContext context) {
    context.isBm; // bina semula bila bahasa ditukar
    final Widget body;
    if (_permissionDenied) {
      body = _buildMessage(
        icon: Icons.videocam_off_outlined,
        text: context.tr('Kebenaran kamera diperlukan untuk mengesan objek.', 'Camera permission is needed to detect objects.'),
        action: context.tr('Buka tetapan', 'Open settings'),
        onAction: () => openAppSettings(),
      );
    } else if (_errorMessage != null) {
      body = _buildMessage(
        icon: Icons.error_outline,
        text: _errorMessage!,
        action: context.tr('Cuba lagi', 'Try again'),
        onAction: (_starting || _initializing) ? null : _initializeSystem,
      );
    } else if (_isCameraInitialized && _cameraController != null) {
      body = _buildCameraView(_cameraController!);
    } else {
      body = _buildMessage(icon: null, text: context.tr('Memuatkan kamera dan model AI...', 'Loading camera and AI model...'));
    }
    return Scaffold(body: body);
  }

  Widget _buildMessage({IconData? icon, required String text, String? action, VoidCallback? onAction}) {
    final p = context.pal;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TopBar(title: Headline(context.tr('Kesan Sekitar', 'Surroundings'), size: 24)),
            const Spacer(),
            if (icon == null)
              const Center(child: CircularProgressIndicator())
            else
              Center(
                child: Container(
                  width: 112,
                  height: 112,
                  decoration: BoxDecoration(color: p.tint, shape: BoxShape.circle),
                  child: Icon(icon, size: 56, color: p.accent),
                ),
              ),
            const SizedBox(height: 20),
            Semantics(
              liveRegion: true,
              child: Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 19, height: 1.4, color: p.textPrimary)),
            ),
            const Spacer(),
            if (action != null) BadgeButton(label: action, badgeIcon: Icons.refresh, onPressed: onAction),
          ],
        ),
      ),
    );
  }

  Widget _buildCameraView(CameraController controller) {
    final p = context.pal;
    // mod portrait: nisbah preview = 1 / nisbah landscape kamera
    final double previewAspect = 1 / controller.value.aspectRatio;

    return SizedBox.expand(
      child: Stack(
        children: [
        Positioned.fill(child: Container(color: Colors.black)),
        // Preview + kotak dalam widget yang SAMA saiz -> kotak sentiasa sejajar
        Positioned.fill(
          child: Align(
            alignment: Alignment.topCenter,
            child: AspectRatio(
              aspectRatio: previewAspect,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ExcludeSemantics(child: CameraPreview(controller)),
                  ValueListenableBuilder<Scene>(
                    valueListenable: _scene,
                    builder: (context, s, _) => CustomPaint(
                      painter: _BoxPainter(s, _name, _isBm ? 'Tulisan' : 'Text', p.highlight, p.onHighlight),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // butang kembali + latency
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                const BackSquare(),
                const Spacer(),
                ValueListenableBuilder<bool>(
                  valueListenable: _settings.speakDetections,
                  builder: (context, on, _) => Semantics(
                    button: true,
                    toggled: on,
                    label: context.tr('Suara objek', 'Object voice'),
                    excludeSemantics: true,
                    onTap: _toggleVoice,
                    onDidGainAccessibilityFocus: _quietForTalkBack,
                    child: Material(
                      color: on ? p.highlight : p.surface,
                      borderRadius: BorderRadius.circular(20),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: _toggleVoice,
                        child: SizedBox(
                          width: 56,
                          height: 48,
                          child: Icon(
                            on ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                            color: on ? p.onHighlight : p.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (kShowLatency) ...[
                  const SizedBox(width: 8),
                  ValueListenableBuilder<int>(
                    valueListenable: _latency,
                    builder: (context, ms, _) => ExcludeSemantics(
                      child: Container(
                        height: 40,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(20)),
                        child: Text('$ms ms',
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: p.textPrimary)),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        // panel bawah: biasa (putih) atau amaran halangan (kuning)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: ValueListenableBuilder<Scene>(
            valueListenable: _scene,
            builder: (context, s, _) => _ResultPanel(
              scene: s,
              bm: _isBm,
              nameOf: _name,
              onRepeat: _repeat,
              onReadAll: _readAll,
              onFocus: _quietForTalkBack,
            ),
          ),
        ),
      ],
      ),
    );
  }
}

class _ResultPanel extends StatelessWidget {
  final Scene scene;
  final bool bm;
  final String Function(String) nameOf;
  final VoidCallback onRepeat;
  final VoidCallback onReadAll;
  final VoidCallback onFocus;
  const _ResultPanel({
    required this.scene,
    required this.bm,
    required this.nameOf,
    required this.onRepeat,
    required this.onReadAll,
    required this.onFocus,
  });

  String _t(String a, String b) => bm ? a : b;

  /// Apa yang ada di kiri / tengah / kanan (objek dahulu, kemudian tulisan).
  String? _at(String pos) {
    for (final o in scene.objects) {
      if (o.position == pos) return nameOf(o.label);
    }
    for (final g in scene.texts) {
      if (g.position == pos) return _t('Tulisan', 'Text');
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final hazard = scene.hazard;
    final warn = hazard != null;
    final showReadAll = !warn && scene.isLongText;

    // TalkBack baca satu ayat penuh, bukan setiap serpihan panel.
    final sentence = scene.speech(bm, nameOf)?.full ??
        (scene.tooFar
            ? _t('Ada objek tetapi tidak jelas. Sila dekatkan kamera.',
                'Something is there but unclear. Move the camera closer.')
            : _t('Halakan kamera ke hadapan.', 'Point the camera ahead.'));

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      decoration: BoxDecoration(
        color: warn ? p.highlight : p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 48,
                height: 5,
                decoration: BoxDecoration(
                  color: warn ? p.onHighlight : p.border,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Semantics(
              container: true,
              label: sentence,
              excludeSemantics: true,
              onDidGainAccessibilityFocus: onFocus,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (hazard != null) ..._warning(p, hazard) else ..._normal(p, sentence),
                  if (!showReadAll) ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        _cell(p, _t('KIRI', 'LEFT'), _at('kiri'), warn),
                        const SizedBox(width: 8),
                        _cell(p, _t('TENGAH', 'CENTRE'), _at('tengah'), warn),
                        const SizedBox(width: 8),
                        _cell(p, _t('KANAN', 'RIGHT'), _at('kanan'), warn),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (showReadAll) ...[
              BadgeButton(
                label: _t('Baca semua', 'Read all'),
                badgeIcon: Icons.description_outlined,
                highlight: true,
                onPressed: onReadAll,
                onFocus: onFocus,
              ),
              const SizedBox(height: 14),
            ],
            BadgeButton(
              label: _t('Dengar semula', 'Listen again'),
              badgeIcon: Icons.replay,
              onPressed: onRepeat,
              onFocus: onFocus,
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _normal(AppPalette p, String sentence) {
    final String title;
    if (scene.objects.isNotEmpty) {
      final names = {for (final o in scene.objects) nameOf(o.label)}.toList();
      title = [
        names.first,
        for (final n in names.skip(1)) n == 'TV' ? n : n.toLowerCase(),
      ].join(', ');
    } else if (scene.isLongText) {
      title = _t('Banyak tulisan', 'A lot of text');
    } else if (scene.texts.isNotEmpty) {
      title = _t('Ada tulisan', 'There is text');
    } else {
      title = sentence;
    }

    return [
      Text(_t('Di hadapan anda', 'In front of you'), style: TextStyle(fontSize: 16, color: p.textSecondary)),
      const SizedBox(height: 2),
      Text(
        title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: AppFonts.heading,
          fontSize: 26,
          fontWeight: FontWeight.w700,
          height: 1.2,
          color: p.textPrimary,
        ),
      ),
      if (scene.texts.isNotEmpty) ...[
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 16, 12),
          decoration: BoxDecoration(color: p.tint, borderRadius: BorderRadius.circular(20)),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(color: p.primary, borderRadius: BorderRadius.circular(16)),
                child: Icon(Icons.title_rounded, size: 30, color: p.onPrimary),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      scene.isLongText ? _t('Bermula dengan', 'It starts with') : _t('Tertulis', 'It says'),
                      style: TextStyle(fontSize: 16, color: p.textSecondary),
                    ),
                    Text(
                      scene.isLongText ? scene.lines.first.text : scene.texts.first.text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AppFonts.heading,
                        fontSize: 23,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                        color: p.accent,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    ];
  }

  List<Widget> _warning(AppPalette p, SceneObject hazard) => [
        Row(
          children: [
            Icon(Icons.warning_amber_rounded, size: 60, color: p.onHighlight),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _t('Awas, di hadapan anda', 'Careful, ahead of you'),
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: p.onHighlight),
                  ),
                  Text(
                    nameOf(hazard.label),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppFonts.heading,
                      fontSize: 34,
                      fontWeight: FontWeight.w800,
                      height: 1.15,
                      color: p.onHighlight,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
          decoration: BoxDecoration(color: p.onHighlight, borderRadius: BorderRadius.circular(20)),
          child: Text(
            Scene.guidance(hazard.label, bm),
            style: const TextStyle(
              fontFamily: AppFonts.heading,
              fontSize: 23,
              fontWeight: FontWeight.w700,
              height: 1.3,
              color: Colors.white,
            ),
          ),
        ),
      ];

  Widget _cell(AppPalette p, String pos, String? name, bool warn) {
    final Color bg = warn
        ? (name == null ? const Color(0xFFFFF3B0) : Colors.white)
        : (name == null ? p.surfaceAlt : p.tint);
    // latar panel amaran sentiasa cerah -> teks sentiasa gelap
    final Color small = warn ? p.onHighlight : p.textSecondary;
    final Color big = warn ? p.onHighlight : (name == null ? p.textSecondary : p.accent);
    return Expanded(
      child: Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(pos, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: small)),
            Text(
              name ?? _t('Tiada', 'None'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: big),
            ),
          ],
        ),
      ),
    );
  }
}

/// Kotak kuning penuh = objek. Kotak biru putus-putus = tulisan.
/// Bentuk garisan berbeza, jadi tak bergantung pada warna sahaja.
/// Koordinat dah 0..1 relatif kepada frame tegak: cuma darab saiz canvas.
class _BoxPainter extends CustomPainter {
  final Scene scene;
  final String Function(String) nameOf;
  final String textLabel;
  final Color boxColor;
  final Color labelColor;
  _BoxPainter(this.scene, this.nameOf, this.textLabel, this.boxColor, this.labelColor);

  static const Color _textBlue = Color(0xFF00507A);

  void _label(Canvas canvas, String text, Offset at, Color color, Color background, {required bool above}) {
    final tp = TextPainter(
      text: TextSpan(
        text: ' $text ',
        style: TextStyle(
          color: color,
          fontSize: 14,
          fontWeight: FontWeight.w700,
          fontFamily: AppFonts.body,
          backgroundColor: background,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final double dy = above && at.dy - tp.height >= 0 ? at.dy - tp.height : at.dy;
    tp.paint(canvas, Offset(at.dx, dy));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final object = Paint()
      ..color = boxColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4;

    for (final o in scene.allObjects) {
      final rect = Rect.fromLTRB(
          o.left * size.width, o.top * size.height, o.right * size.width, o.bottom * size.height);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(14)), object);
      _label(canvas, '${nameOf(o.label)} ${(o.confidence * 100).toStringAsFixed(0)}%',
          Offset(rect.left + 6, rect.top), labelColor, boxColor,
          above: true);
    }

    final white = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7;
    final dash = Paint()
      ..color = _textBlue
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4;

    for (var i = 0; i < scene.lines.length; i++) {
      final l = scene.lines[i];
      final rect = Rect.fromLTRB(
              l.left * size.width, l.top * size.height, l.right * size.width, l.bottom * size.height)
          .inflate(5);
      final path = Path()..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(8)));
      canvas.drawPath(path, white); // garisan putih di bawah: jelas atas latar gelap
      for (final m in path.computeMetrics()) {
        for (double d = 0; d < m.length; d += 14) {
          canvas.drawPath(m.extractPath(d, d + 8), dash);
        }
      }
      if (i == 0) {
        _label(canvas, textLabel, Offset(rect.left, rect.top - 3), Colors.white, _textBlue, above: true);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BoxPainter oldDelegate) => oldDelegate.scene != scene;
}
