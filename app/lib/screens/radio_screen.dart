import 'dart:async';

import 'package:flutter/material.dart';
import 'package:livekit_client/livekit_client.dart' show Participant;
import 'package:share_plus/share_plus.dart';

import '../config.dart';
import '../main.dart';
import '../services/api.dart';
import '../services/radio_service.dart';
import 'conversa_screen.dart';
import 'gravacoes_screen.dart';
import 'video_screen.dart';

/// A tela do rádio: membros, botão PTT, gravação e convites.
class RadioScreen extends StatefulWidget {
  const RadioScreen({super.key, required this.frequenciaId});
  final int frequenciaId;

  @override
  State<RadioScreen> createState() => _RadioScreenState();
}

class _RadioScreenState extends State<RadioScreen> {
  late final RadioService _radio = RadioService(widget.frequenciaId);
  Map<String, dynamic>? _info;
  bool _travado = false; // modo "mãos livres": toca uma vez para falar, outra para parar
  bool _mudandoGravacao = false;
  Timer? _acordado;

  @override
  void initState() {
    super.initState();
    _radio.addListener(_atualizar);
    _carregarInfo();
    _radio.conectar();
    // enquanto alguém está na frequência, atualiza a lista de pessoas e
    // o servidor grátis não "dorme"
    _acordado = Timer.periodic(const Duration(minutes: 2), (_) => _carregarInfo(silencioso: true));
  }

  void _atualizar() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _acordado?.cancel();
    _radio.removeListener(_atualizar);
    _radio.dispose();
    super.dispose();
  }

  Future<void> _carregarInfo({bool silencioso = false}) async {
    try {
      final i = await Api.i.frequencia(widget.frequenciaId);
      if (mounted) setState(() => _info = i);
    } catch (e) {
      if (mounted && !silencioso) aviso(context, '$e');
    }
  }

  List<Map<String, dynamic>> get _membros =>
      List<Map<String, dynamic>>.from(_info?['membros'] ?? const []);
  String get _codigo => (_info?['codigo'] ?? '') as String;
  /// A IA (texto, resumo e PDF) só aparece se estiver ligada no servidor.
  bool get _temIa => _info?['ia'] == true;
  bool get _souDono => _info?['dono'] == Api.i.usuario?.matricula;

  Participant? _online(String matricula) {
    for (final p in _radio.conectados) {
      if (p.identity == matricula) return p;
    }
    return null;
  }

  // ---------- PTT ----------
  Future<void> _pttDown() async {
    if (_travado || _radio.noVideo) return;
    final ok = await _radio.apertar();
    if (!ok && mounted) aviso(context, 'Canal ocupado: ${_radio.falandoAgora?.name ?? 'alguém'} está falando.');
  }

  void _pttUp() {
    if (!_travado) _radio.soltar();
  }

  Future<void> _pttToque() async {
    if (!_travado) return;
    if (_radio.transmitindo) {
      await _radio.soltar();
    } else {
      final ok = await _radio.apertar();
      if (!ok && mounted) aviso(context, 'Canal ocupado.');
    }
  }

  // ---------- pessoas ----------
  Future<void> _adicionarPessoa() async {
    final max = (_info?['maxPessoas'] ?? 10) as int;
    if (_membros.length >= max) return aviso(context, 'Frequência cheia (máx. $max).');
    final c = TextEditingController();
    final matricula = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Adicionar pessoa'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: c,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'Matrícula'),
          ),
          const SizedBox(height: 12),
          const Text('A pessoa precisa ter o app e o cadastro. Se ainda não tem, use "Convidar".',
              style: TextStyle(fontSize: 12, color: Colors.white60)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Adicionar')),
        ],
      ),
    );
    if (matricula == null || matricula.isEmpty) return;
    try {
      await Api.i.adicionarMembro(widget.frequenciaId, matricula);
      await _carregarInfo();
      if (mounted) aviso(context, 'Pessoa adicionada.');
    } catch (e) {
      if (mounted) aviso(context, '$e');
    }
  }

  void _convidar() {
    final nome = _info?['nome'] ?? 'nossa frequência';
    Share.share(
      'Entre na frequência "$nome" do $nomeApp.\n'
      'Código: $_codigo\n\n'
      '1) Baixe o app: $apkUrlPadrao\n'
      '2) Abra o arquivo e toque em Instalar (permita "instalar desta fonte"; '
      'se o Play Protect avisar, toque em "Mais detalhes" > "Instalar mesmo assim").\n'
      '3) No cadastro, coloque sua matrícula, seu nome, um PIN de 4 números e o Código da equipe: $_codigo\n'
      'Pronto: você já entra direto na frequência.',
    );
  }

  Future<void> _remover(Map<String, dynamic> m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remover ${m['nome']}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remover')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.i.removerMembro(widget.frequenciaId, m['matricula'] as String);
      await _carregarInfo();
    } catch (e) {
      if (mounted) aviso(context, '$e');
    }
  }

  // ---------- gravação ----------
  Future<void> _alternarGravacao() async {
    if (_info?['gravacao'] != true) {
      return aviso(context, 'A gravação ainda não foi configurada no servidor.');
    }
    if (!_radio.gravando) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Gravar a conversa?'),
          content: Text('Todos na frequência verão o aviso "GRAVANDO". '
              '${_temIa ? 'Quando parar, a IA transforma a conversa em texto e você pode enviar em PDF.' : 'Quando parar, o áudio fica em "Gravações" para ouvir.'}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Gravar')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _mudandoGravacao = true);
    try {
      if (_radio.gravando) {
        final gid = await Api.i.pararGravacao(widget.frequenciaId);
        if (mounted && gid != null) {
          Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => _temIa
                ? ConversaScreen(inicial: {'id': gid, 'status': 'processando'})
                : GravacoesScreen(frequenciaId: widget.frequenciaId),
          ));
        }
      } else {
        await Api.i.iniciarGravacao(widget.frequenciaId);
      }
    } catch (e) {
      if (mounted) aviso(context, '$e');
    } finally {
      if (mounted) setState(() => _mudandoGravacao = false);
    }
  }

  void _abrirVideo() {
    if (_radio.transmitindo) _radio.soltar();
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => VideoScreen(radio: _radio, titulo: '${_info?['nome'] ?? 'Frequência'}'),
    ));
  }

  // ---------- interface ----------
  @override
  Widget build(BuildContext context) {
    final falando = _radio.falandoAgora;
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text((_info?['nome'] ?? 'Frequência') as String),
          if (_codigo.isNotEmpty)
            Text('Código $_codigo', style: const TextStyle(fontSize: 12, color: Colors.white60)),
        ]),
        actions: [
          IconButton(
            tooltip: 'Chamada de vídeo',
            icon: Icon(Icons.videocam, color: _radio.videoAtivo ? Colors.greenAccent : null),
            onPressed: _radio.conectado ? _abrirVideo : null,
          ),
          IconButton(
            tooltip: 'Gravações',
            icon: const Icon(Icons.library_music),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => GravacoesScreen(frequenciaId: widget.frequenciaId, comIa: _temIa),
            )),
          ),
        ],
      ),
      body: Column(children: [
        if (_radio.gravando)
          Container(
            width: double.infinity,
            color: Colors.red.shade700,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            child: Text('● GRAVANDO${_radio.gravandoPor != null ? ' (por ${_radio.gravandoPor})' : ''}',
                textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
        if (_radio.videoAtivo && !_radio.noVideo)
          Material(
            color: Colors.green.shade800,
            child: ListTile(
              leading: const Icon(Icons.videocam),
              title: const Text('Chamada de vídeo em andamento'),
              trailing: const Text('ENTRAR', style: TextStyle(fontWeight: FontWeight.bold)),
              onTap: _abrirVideo,
            ),
          ),
        if (_radio.erro != null)
          MaterialBanner(
            content: Text(_radio.erro!),
            actions: [TextButton(onPressed: _radio.conectar, child: const Text('Tentar de novo'))],
          ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              for (final m in _membros) _linhaMembro(m),
              ListTile(
                leading: const CircleAvatar(child: Icon(Icons.person_add)),
                title: Text('Adicionar pessoa (${_membros.length}/${_info?['maxPessoas'] ?? 10})'),
                onTap: _adicionarPessoa,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            _radio.conectando
                ? 'Conectando…'
                : !_radio.conectado
                    ? 'Desconectado'
                    : _radio.transmitindo
                        ? 'Você está falando'
                        : falando != null
                            ? '${falando.name} está falando'
                            : _travado
                                ? 'Toque para falar'
                                : 'Segure para falar',
            style: const TextStyle(fontSize: 16, color: Colors.white70),
          ),
        ),
        _botaoPtt(_radio.canalOcupado),
        const SizedBox(height: 12),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _acao(_radio.altoFalante ? Icons.volume_up : Icons.hearing,
                  _radio.altoFalante ? 'Viva-voz' : 'Fone', _radio.alternarAltoFalante),
              _acao(_travado ? Icons.lock : Icons.lock_open, _travado ? 'Travado' : 'Segurar', () {
                if (_radio.transmitindo) _radio.soltar();
                setState(() => _travado = !_travado);
              }),
              _acao(_radio.gravando ? Icons.stop_circle : Icons.fiber_manual_record,
                  _radio.gravando ? 'Parar' : 'Gravar', _mudandoGravacao ? null : _alternarGravacao,
                  cor: _radio.gravando ? Colors.redAccent : null),
              _acao(Icons.share, 'Convidar', _convidar),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _linhaMembro(Map<String, dynamic> m) {
    final p = _online(m['matricula'] as String);
    final fala = p != null && _radio.estaFalando(p);
    final eu = m['matricula'] == Api.i.usuario?.matricula;
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: fala ? corDestaque : (p != null ? Colors.green.shade700 : Colors.white12),
        child: Icon(fala ? Icons.graphic_eq : Icons.person, color: fala ? Colors.black : Colors.white),
      ),
      title: Text('${m['nome']}${eu ? ' (você)' : ''}'),
      subtitle: Text(fala ? 'Falando…' : (p != null ? 'Na frequência' : 'Fora · ${m['matricula']}')),
      onLongPress: (!eu && _souDono) ? () => _remover(m) : null,
    );
  }

  Widget _botaoPtt(bool ocupado) {
    final ativo = _radio.transmitindo;
    final cor = !_radio.conectado
        ? Colors.white12
        : ativo
            ? Colors.redAccent
            : ocupado
                ? Colors.white24
                : corDestaque;
    return Listener(
      onPointerDown: (_) => _pttDown(),
      onPointerUp: (_) => _pttUp(),
      onPointerCancel: (_) => _pttUp(),
      child: GestureDetector(
        onTap: _pttToque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: ativo ? 190 : 170,
          height: ativo ? 190 : 170,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: cor,
            boxShadow: [
              if (ativo) BoxShadow(color: Colors.redAccent.withOpacity(.6), blurRadius: 40, spreadRadius: 6),
            ],
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(ativo ? Icons.mic : Icons.mic_none, size: 64, color: Colors.black),
            const Text('PTT', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Colors.black)),
          ]),
        ),
      ),
    );
  }

  Widget _acao(IconData icone, String rotulo, VoidCallback? onTap, {Color? cor}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icone, color: cor),
          const SizedBox(height: 4),
          Text(rotulo, style: const TextStyle(fontSize: 12)),
        ]),
      ),
    );
  }
}
