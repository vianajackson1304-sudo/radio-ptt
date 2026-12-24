import 'package:flutter/material.dart';

import '../main.dart';
import '../services/api.dart';
import '../services/radio_local.dart';

/// Rádio sem internet, pela mesma rede Wi-Fi.
class RadioLocalScreen extends StatefulWidget {
  const RadioLocalScreen({super.key, required this.canal});
  final String canal;

  @override
  State<RadioLocalScreen> createState() => _RadioLocalScreenState();
}

class _RadioLocalScreenState extends State<RadioLocalScreen> {
  late final RadioLocal _r = RadioLocal(canal: widget.canal, nome: Api.i.usuario?.nome ?? 'Sem nome');

  @override
  void initState() {
    super.initState();
    _r.addListener(_atualizar);
    _r.ligar();
  }

  void _atualizar() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _r.removeListener(_atualizar);
    _r.dispose();
    super.dispose();
  }

  Future<void> _apertar() async {
    final ok = await _r.apertar();
    if (!ok && mounted) aviso(context, 'Canal ocupado: ${_r.falandoAgora ?? 'alguém'} está falando.');
  }

  @override
  Widget build(BuildContext context) {
    final fala = _r.falandoAgora;
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Canal ${widget.canal}'),
          const Text('Sem internet · só Wi-Fi local', style: TextStyle(fontSize: 12, color: Colors.white60)),
        ]),
      ),
      body: Column(children: [
        if (_r.erro != null)
          MaterialBanner(
            content: Text(_r.erro!),
            actions: [TextButton(onPressed: _r.pronto ? null : _r.ligar, child: const Text('Tentar de novo'))],
          ),
        Expanded(
          child: ListView(children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _r.semRede
                    ? 'Você não está em nenhum Wi-Fi. Um celular liga o "Roteador Wi-Fi" (hotspot) e os outros entram nele. Não precisa de internet.'
                    : 'Todos precisam estar no mesmo Wi-Fi e no canal ${widget.canal}. A voz chega só até onde o Wi-Fi alcança e não é criptografada.',
                style: const TextStyle(color: Colors.white70),
              ),
            ),
            const ListTile(
              leading: CircleAvatar(backgroundColor: Colors.green, child: Icon(Icons.person, color: Colors.white)),
              title: Text('Você'),
            ),
            for (final p in _r.pessoas.values)
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: p.nome == fala ? corDestaque : Colors.green.shade700,
                  child: Icon(p.nome == fala ? Icons.graphic_eq : Icons.person, color: Colors.white),
                ),
                title: Text(p.nome),
              ),
            if (_r.pessoas.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Procurando celulares por perto…', style: TextStyle(color: Colors.white60)),
              ),
          ]),
        ),
        Text(
          !_r.pronto ? 'Ligando…' : _r.transmitindo ? 'Você está falando' : fala != null ? '$fala está falando' : 'Segure para falar',
          style: const TextStyle(fontSize: 16, color: Colors.white70),
        ),
        const SizedBox(height: 8),
        Listener(
          onPointerDown: (_) => _apertar(),
          onPointerUp: (_) => _r.soltar(),
          onPointerCancel: (_) => _r.soltar(),
          child: Container(
            width: 170,
            height: 170,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: !_r.pronto || fala != null ? Colors.white24 : _r.transmitindo ? Colors.redAccent : corDestaque,
            ),
            child: const Icon(Icons.mic, size: 72, color: Colors.black),
          ),
        ),
        const SafeArea(top: false, child: SizedBox(height: 32)),
      ]),
    );
  }
}
