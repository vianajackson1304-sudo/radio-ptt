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

  bool conectando = false;
  bool conectado = false;
  bool transmitindo = false;
  bool altoFalante = true;
  bool gravando = false;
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
          adaptiveStream: false,
          dynacast: false,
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
          notifyListeners();
        })
        ..on<RoomMetadataChangedEvent>((_) => _lerMetadados())
        ..listen((_) => notifyListeners());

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
      notifyListeners();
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

  bool get canalOcupado => falandoAgora != null;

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
    desconectar();
    super.dispose();
  }
}
