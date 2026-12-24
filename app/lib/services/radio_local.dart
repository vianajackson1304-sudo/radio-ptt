import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import 'package:record/record.dart';

import '../config.dart';

class PessoaLocal {
  PessoaLocal(this.nome, this.endereco) : visto = DateTime.now();
  String nome;
  InternetAddress endereco;
  DateTime visto;
}

/// Rádio sem internet: os celulares se acham na mesma rede Wi-Fi (ou no
/// roteador Wi-Fi de um deles) e a voz vai direto de um para o outro.
///
/// Pacote: "RPT1" | tipo (1) | canal (4) | id de quem envia (4) | conteúdo
class RadioLocal extends ChangeNotifier {
  RadioLocal({required this.canal, required this.nome});

  static const _porta = 47333;
  static const _taxa = 16000;
  static const _ola = 0, _voz = 1, _fim = 2, _tchau = 3;
  static const _nativo = MethodChannel('radio_ptt/rede');

  final String canal;
  final String nome;
  final int _id = Random.secure().nextInt(0x7fffffff);
  final Map<int, PessoaLocal> pessoas = {};
  final AudioRecorder _microfone = AudioRecorder();

  RawDatagramSocket? _socket;
  Timer? _busca, _limite, _silencio;
  StreamSubscription<Uint8List>? _captura;
  bool _fechado = false;
  bool _apertado = false;

  bool pronto = false;
  bool semRede = false;
  bool transmitindo = false;
  int? _falando;
  String? erro;

  String? get falandoAgora => _falando == null ? null : (pessoas[_falando]?.nome ?? 'Alguém');

  /// Número do canal, igual em todos os celulares (FNV-1a).
  late final int _canalId = () {
    var h = 0x811c9dc5;
    for (final b in utf8.encode(canal.trim().toUpperCase())) {
      h = ((h ^ b) * 0x01000193) & 0xffffffff;
    }
    return h;
  }();

  Future<void> ligar() async {
    try {
      if (!await _microfone.hasPermission()) {
        erro = 'Permita o uso do microfone para falar no rádio.';
        return;
      }
      try {
        await _nativo.invokeMethod('usarWifi');
      } catch (_) {/* aparelho sem esse recurso: segue normal */}
      await FlutterPcmSound.setLogLevel(LogLevel.none);
      await FlutterPcmSound.setup(sampleRate: _taxa, channelCount: 1);
      final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _porta);
      if (_fechado) return s.close();
      s.broadcastEnabled = true;
      s.listen((e) {
        if (e != RawSocketEvent.read) return;
        for (var d = s.receive(); d != null; d = s.receive()) {
          _receber(d);
        }
      });
      _socket = s;
      pronto = true;
      erro = null;
      await _procurar();
      _busca = Timer.periodic(const Duration(seconds: 4), (_) => _procurar());
    } catch (e) {
      erro = 'Não foi possível ligar o rádio local: $e';
    } finally {
      if (!_fechado) notifyListeners();
    }
  }

  Uint8List _pacote(int tipo, [List<int> conteudo = const []]) {
    final p = Uint8List(13 + conteudo.length);
    p.setAll(0, const [0x52, 0x50, 0x54, 0x31]);
    ByteData.sublistView(p)
      ..setUint8(4, tipo)
      ..setUint32(5, _canalId)
      ..setUint32(9, _id);
    p.setAll(13, conteudo);
    return p;
  }

  void _enviar(Uint8List p, InternetAddress para) {
    try {
      _socket?.send(p, para, _porta);
    } catch (_) {}
  }

  void _paraTodos(Uint8List p) {
    for (final x in pessoas.values) {
      _enviar(p, x.endereco);
    }
  }

  /// Chama os celulares da mesma rede e tira quem sumiu.
  Future<void> _procurar() async {
    final ola = _pacote(_ola, utf8.encode(nome));
    var achouRede = false;
    try {
      for (final rede in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        if (!RegExp(r'^(wlan|swlan|ap|softap|en|eth)').hasMatch(rede.name)) continue;
        for (final a in rede.addresses) {
          if (a.isLoopback) continue;
          achouRede = true;
          final prefixo = a.address.substring(0, a.address.lastIndexOf('.'));
          for (var i = 1; i < 255; i++) {
            final ip = '$prefixo.$i';
            if (ip != a.address) _enviar(ola, InternetAddress(ip));
            if (i % 32 == 0) await Future<void>.delayed(const Duration(milliseconds: 8));
          }
        }
      }
    } catch (_) {}
    if (_fechado) return;
    semRede = !achouRede;
    final corte = DateTime.now().subtract(const Duration(seconds: 13));
    pessoas.removeWhere((_, p) => p.visto.isBefore(corte));
    notifyListeners();
  }

  void _receber(Datagram d) {
    final p = d.data;
    if (p.length < 13 || p[0] != 0x52 || p[1] != 0x50 || p[2] != 0x54 || p[3] != 0x31) return;
    final b = ByteData.sublistView(p);
    final de = b.getUint32(9);
    if (b.getUint32(5) != _canalId || de == _id) return;
    switch (b.getUint8(4)) {
      case _ola:
        final n = utf8.decode(p.sublist(13), allowMalformed: true);
        final curto = n.length > 40 ? n.substring(0, 40) : n;
        final atual = pessoas[de];
        if (atual == null) {
          if (pessoas.length >= 9) return;
          pessoas[de] = PessoaLocal(curto, d.address);
          _enviar(_pacote(_ola, utf8.encode(nome)), d.address);
          notifyListeners();
        } else {
          atual
            ..nome = curto
            ..endereco = d.address
            ..visto = DateTime.now();
        }
      case _voz:
        if (transmitindo || !pessoas.containsKey(de)) return;
        if (_falando != null && _falando != de) return; // um de cada vez
        if (_falando == null) {
          _falando = de;
          notifyListeners();
        }
        _silencio?.cancel();
        _silencio = Timer(const Duration(milliseconds: 800), _liberarCanal);
        final n = (p.length - 13) & ~1;
        if (n == 0) return;
        final som = Uint8List.fromList(p.sublist(13, 13 + n));
        FlutterPcmSound.feed(PcmArrayInt16(bytes: ByteData.sublistView(som)));
      case _fim:
        if (_falando == de) _liberarCanal();
      case _tchau:
        pessoas.remove(de);
        if (_falando == de) _falando = null;
        notifyListeners();
    }
  }

  void _liberarCanal() {
    _silencio?.cancel();
    if (_fechado || _falando == null) return;
    _falando = null;
    notifyListeners();
  }

  Future<bool> apertar() async {
    if (!pronto || transmitindo) return true;
    if (_falando != null) {
      HapticFeedback.vibrate();
      return false;
    }
    _apertado = true;
    transmitindo = true;
    notifyListeners();
    HapticFeedback.heavyImpact();
    try {
      final voz = await _microfone.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: _taxa,
        numChannels: 1,
        autoGain: true,
        noiseSuppress: true,
      ));
      _captura = voz.listen((dados) {
        // pedaços pequenos passam melhor pelo Wi-Fi
        for (var i = 0; i < dados.length; i += 960) {
          _paraTodos(_pacote(_voz, dados.sublist(i, min(i + 960, dados.length))));
        }
      });
      _limite = Timer(tempoMaximoTransmissao, soltar);
      if (!_apertado) await _pararMicrofone(); // soltou antes de o microfone abrir
    } catch (e) {
      erro = 'Falha no microfone: $e';
      await _pararMicrofone();
    }
    return true;
  }

  Future<void> soltar() async {
    _apertado = false;
    if (_captura != null) await _pararMicrofone();
  }

  Future<void> _pararMicrofone() async {
    _limite?.cancel();
    final c = _captura;
    _captura = null;
    try {
      await _microfone.stop();
    } catch (_) {}
    await c?.cancel();
    _paraTodos(_pacote(_fim));
    transmitindo = false;
    if (!_fechado) notifyListeners();
  }

  Future<void> _desligar() async {
    _busca?.cancel();
    _limite?.cancel();
    _silencio?.cancel();
    _paraTodos(_pacote(_tchau));
    final c = _captura;
    _captura = null;
    try {
      await _microfone.stop();
      await c?.cancel();
      await _microfone.dispose();
      await FlutterPcmSound.release();
    } catch (_) {}
    _socket?.close();
    _socket = null;
    try {
      await _nativo.invokeMethod('soltarWifi');
    } catch (_) {}
  }

  @override
  void dispose() {
    _fechado = true;
    _desligar();
    super.dispose();
  }
}
