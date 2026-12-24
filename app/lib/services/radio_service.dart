import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';

import '../config.dart';
import 'api.dart';

/// Estado da frequência: quem está conectado, quem está falando,
/// se está gravando, e o botão PTT.
class RadioService extends ChangeNotifier {
  RadioService(this.frequenciaId);

  final int frequenciaId;

  Room? _room;
  EventsListener<RoomEvent>? _ouvinte;
  Timer? _limite;
  bool _fechado = false;

  bool conectando = false;
  bool conectado = false;
  bool transmitindo = false;
  bool altoFalante = true;
  bool gravando = false;
  bool noVideo = false; // estou na tela da chamada de vídeo
  CameraPosition _camera = CameraPosition.front;
  String? gravandoPor;
  String? erro;

  /// Conecta na frequência e deixa o microfone publicado, porém mudo,
  /// para o PTT responder na hora.
  Future<void> conectar() async {
    if (conectando || conectado) return;
    conectando = true;
    erro = null;
    notifyListeners();
    var etapa = 'microfone';
    try {
      final perm = await Permission.microphone.request();
      if (!perm.isGranted) {
        erro = 'Permita o uso do microfone nas configurações do celular para falar no rádio.';
        if (perm.isPermanentlyDenied) await openAppSettings();
        return;
      }
      etapa = 'servidor';
      final t = await Api.i.tokenAudio(frequenciaId);
      etapa = 'áudio';
      final room = Room(
        roomOptions: const RoomOptions(
          // economiza dados: só manda o vídeo que alguém está vendo
          adaptiveStream: true,
          dynacast: true,
          defaultCameraCaptureOptions: CameraCaptureOptions(params: VideoParametersPresets.h360_169),
          defaultAudioCaptureOptions: AudioCaptureOptions(
            echoCancellation: true,
            noiseSuppression: true,
            autoGainControl: true,
          ),
          defaultAudioPublishOptions: AudioPublishOptions(dtx: true),
        ),
      );
      _room = room;
      _ouvinte = room.createListener()
        ..on<RoomDisconnectedEvent>((_) {
          conectado = false;
          transmitindo = false;
          noVideo = false;
          if (!_fechado) notifyListeners();
        })
        ..on<RoomMetadataChangedEvent>((_) => _lerMetadados())
        ..listen((_) {
          if (!_fechado) notifyListeners();
        });

      // Limpa espaços/quebras de linha e garante o "wss://" no endereço.
      var url = (t['url'] as String).replaceAll(RegExp(r'\s+'), '');
      if (!url.startsWith('ws://') && !url.startsWith('wss://')) {
        url = 'wss://${url.replaceFirst(RegExp(r'^https?://'), '')}';
      }
      final token = (t['token'] as String).trim();
      await room.connect(url, token);
      conectado = true;
      _lerMetadados();

      // Publica o microfone já mudo, para o PTT responder na hora.
      etapa = 'microfone';
      try {
        await room.localParticipant?.setMicrophoneEnabled(true);
        await room.localParticipant?.setMicrophoneEnabled(false);
      } catch (e) {
        debugPrint('Microfone: $e');
      }
      try {
        await Hardware.instance.setSpeakerphoneOn(altoFalante);
      } catch (e) {
        debugPrint('Alto-falante: $e');
      }
    } catch (e) {
      final detalhe = e.toString();
      erro = e is ApiErro
          ? e.mensagem
          : 'Falha na conexão ($etapa): '
              '${detalhe.length > 140 ? detalhe.substring(0, 140) : detalhe}';
      conectado = false;
      await _room?.dispose();
      _room = null;
    } finally {
      conectando = false;
      if (!_fechado) notifyListeners();
    }
  }

  void _lerMetadados() {
    final m = _room?.metadata;
    try {
      final j = (m == null || m.isEmpty) ? {} : jsonDecode(m) as Map;
      final antes = gravando;
      gravando = j['gravando'] == true;
      gravandoPor = j['por'] as String?;
      if (gravando && !antes) HapticFeedback.mediumImpact();
    } catch (_) {}
    notifyListeners();
  }

  /// Pessoas conectadas agora (eu primeiro).
  List<Participant> get conectados {
    final r = _room;
    if (r == null) return [];
    return [
      if (r.localParticipant != null) r.localParticipant!,
      ...r.remoteParticipants.values,
    ];
  }

  bool estaFalando(Participant p) =>
      p is LocalParticipant ? transmitindo : p.audioTrackPublications.any((t) => !t.muted);

  /// Quem está com o canal (outra pessoa), se houver.
  Participant? get falandoAgora {
    for (final p in _room?.remoteParticipants.values ?? const <RemoteParticipant>[]) {
      if (estaFalando(p)) return p;
    }
    return null;
  }

  /// Na chamada de vídeo todos falam livremente, então o canal não trava.
  bool get canalOcupado => falandoAgora != null && !videoAtivo;

  // ---------- vídeo ----------
  VideoTrack? videoDe(Participant p) {
    for (final t in p.videoTrackPublications) {
      final v = t.track;
      if (!t.muted && v is VideoTrack) return v;
    }
    return null;
  }

  bool microfoneAberto(Participant p) => estaFalando(p);

  bool get cameraLigada {
    final eu = _room?.localParticipant;
    return eu != null && videoDe(eu) != null;
  }

  /// Alguém está com a câmera ligada nesta frequência?
  bool get videoAtivo =>
      noVideo || (_room?.remoteParticipants.values.any((p) => p.videoTrackPublications.any((t) => !t.muted)) ?? false);

  /// Liga câmera e microfone. Devolve a mensagem de erro, se houver.
  Future<String?> entrarNoVideo() async {
    final eu = _room?.localParticipant;
    if (!conectado || eu == null) return 'Conecte na frequência primeiro.';
    _limite?.cancel();
    noVideo = true;
    transmitindo = true;
    notifyListeners();
    try {
      await eu.setMicrophoneEnabled(true);
      if (!(await Permission.camera.request()).isGranted) {
        return 'Sem permissão da câmera: você entra só com a voz.';
      }
      if (!noVideo) return null; // saiu antes de responder
      await eu.setCameraEnabled(true);
      if (!noVideo) await eu.setCameraEnabled(false);
      return null;
    } catch (e) {
      debugPrint('Vídeo: $e');
      return 'Não foi possível ligar a câmera.';
    } finally {
      if (!_fechado) notifyListeners();
    }
  }

  Future<void> sairDoVideo() async {
    if (!noVideo) return;
    noVideo = false;
    transmitindo = false;
    final eu = _room?.localParticipant;
    try {
      await eu?.setMicrophoneEnabled(false);
      await eu?.setCameraEnabled(false);
    } catch (e) {
      debugPrint('Vídeo: $e');
    }
    if (!_fechado) notifyListeners();
  }

  Future<void> alternarMicrofoneVideo() async {
    if (!noVideo) return;
    transmitindo = !transmitindo;
    notifyListeners();
    await _room?.localParticipant?.setMicrophoneEnabled(transmitindo);
  }

  Future<void> alternarCamera() async {
    try {
      if (!cameraLigada && !(await Permission.camera.request()).isGranted) return;
      await _room?.localParticipant?.setCameraEnabled(!cameraLigada);
    } catch (e) {
      debugPrint('Câmera: $e');
    }
    if (!_fechado) notifyListeners();
  }

  Future<void> virarCamera() async {
    for (final t in _room?.localParticipant?.videoTrackPublications ?? const <LocalTrackPublication<LocalVideoTrack>>[]) {
      final v = t.track;
      if (v == null) continue;
      try {
        await v.setCameraPosition(_camera.switched());
        _camera = _camera.switched();
      } catch (e) {
        debugPrint('Virar câmera: $e');
      }
    }
  }

  /// Aperta o PTT. Retorna false se outra pessoa já estiver falando.
  Future<bool> apertar() async {
    if (!conectado || transmitindo) return true;
    if (canalOcupado) {
      HapticFeedback.vibrate();
      return false;
    }
    transmitindo = true;
    notifyListeners();
    HapticFeedback.heavyImpact();
    SystemSound.play(SystemSoundType.click);
    await _room?.localParticipant?.setMicrophoneEnabled(true);
    _limite?.cancel();
    _limite = Timer(tempoMaximoTransmissao, soltar);
    return true;
  }

  Future<void> soltar() async {
    _limite?.cancel();
    if (!transmitindo) return;
    transmitindo = false;
    notifyListeners();
    await _room?.localParticipant?.setMicrophoneEnabled(false);
    HapticFeedback.lightImpact();
  }

  Future<void> alternarAltoFalante() async {
    altoFalante = !altoFalante;
    await Hardware.instance.setSpeakerphoneOn(altoFalante);
    notifyListeners();
  }

  Future<void> desconectar() async {
    _limite?.cancel();
    await _ouvinte?.dispose();
    await _room?.disconnect();
    await _room?.dispose();
    _room = null;
    conectado = false;
    transmitindo = false;
  }

  @override
  void dispose() {
    _fechado = true;
    desconectar();
    super.dispose();
  }
}
