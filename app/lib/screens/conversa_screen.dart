import 'dart:async';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../main.dart';
import '../services/api.dart';
import '../services/salvos.dart';

/// A conversa em texto: resumo, ações e quem falou o quê.
class ConversaScreen extends StatefulWidget {
  const ConversaScreen({super.key, required this.inicial, this.salva = false});
  final Map<String, dynamic> inicial;
  final bool salva; // aberta do celular, sem consultar o servidor

  @override
  State<ConversaScreen> createState() => _ConversaScreenState();
}

class _ConversaScreenState extends State<ConversaScreen> {
  late Map<String, dynamic> _g = widget.inicial;
  Timer? _timer;
  bool _pdf = false;

  int get _id => widget.inicial['id'] as int;
  List<Map<String, dynamic>> get _falas => List<Map<String, dynamic>>.from(_g['falas'] ?? const []);
  Map<String, dynamic>? get _alinhamento =>
      _g['alinhamento'] == null ? null : Map<String, dynamic>.from(_g['alinhamento'] as Map);
  String get _status => (_g['status'] ?? 'processando') as String;

  @override
  void initState() {
    super.initState();
    if (!widget.salva) _buscar();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _buscar({bool tentar = false}) async {
    try {
      final g = await Api.i.conversa(_id, tentar: tentar);
      if (!mounted) return;
      setState(() => _g = g);
      if (_falas.isNotEmpty) await Salvos.guardar(g);
      if (_status == 'processando' || _status == 'gravando') {
        _timer = Timer(const Duration(seconds: 4), _buscar);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _g = {..._g, 'status': 'erro', 'erro': e is ApiErro ? e.mensagem : 'Sem conexão com o servidor.'});
      }
    }
  }

  String _hora(String iso) {
    final d = DateTime.tryParse(iso)?.toLocal();
    if (d == null) return '';
    return '${'${d.hour}'.padLeft(2, '0')}:${'${d.minute}'.padLeft(2, '0')}';
  }

  List<String> _lista(String campo) => [for (final x in (_alinhamento?[campo] ?? const []) as List) '$x'];
  List<Map> get _acoes => [for (final x in (_alinhamento?['acoes'] ?? const []) as List) x as Map];

  void _compartilharTexto() {
    final a = _alinhamento;
    final b = StringBuffer('*Alinhamento – ${_g['frequencia'] ?? 'Rádio PTT'}*\n');
    if (a != null) {
      b.writeln('\n*Resumo*\n${a['resumo']}');
      if (_lista('decisoes').isNotEmpty) b.writeln('\n*Decisões*\n${_lista('decisoes').map((d) => '• $d').join('\n')}');
      if (_acoes.isNotEmpty) {
        b.writeln('\n*Ações*');
        for (final x in _acoes) {
          b.writeln('• ${x['acao']} (${x['responsavel']}, ${x['prazo']})');
        }
      }
      if (_lista('pendencias').isNotEmpty) {
        b.writeln('\n*Pendências*\n${_lista('pendencias').map((d) => '• $d').join('\n')}');
      }
    }
    b.writeln('\n*Conversa*');
    for (final f in _falas) {
      b.writeln('[${_hora('${f['hora']}')}] ${f['nome']}: ${f['texto']}');
    }
    Share.share(b.toString());
  }

  Future<void> _compartilharPdf() async {
    setState(() => _pdf = true);
    try {
      final arq = await Salvos.pdf(_g);
      if (!widget.salva || !await arq.exists()) await Api.i.baixarAlinhamento(_id, arq);
      await Share.shareXFiles([XFile(arq.path, mimeType: 'application/pdf')], text: 'Alinhamento da equipe');
    } catch (e) {
      if (mounted) aviso(context, e is ApiErro ? e.mensagem : 'Sem conexão para gerar o PDF.');
    } finally {
      if (mounted) setState(() => _pdf = false);
    }
  }

  Widget _titulo(String t) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 6),
        child: Text(t, style: const TextStyle(color: corDestaque, fontSize: 16, fontWeight: FontWeight.bold)),
      );

  @override
  Widget build(BuildContext context) {
    final a = _alinhamento;
    return Scaffold(
      appBar: AppBar(title: const Text('Conversa em texto')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        if (_status == 'processando' || _status == 'gravando')
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Column(children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(_status == 'gravando' ? 'A gravação ainda está em andamento.' : 'A IA está transformando a conversa em texto…'),
            ]),
          ),
        if (_g['erro'] != null)
          Card(
            color: Colors.red.shade900,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${_g['erro']}'),
                TextButton(onPressed: () => _buscar(tentar: true), child: const Text('Tentar de novo')),
              ]),
            ),
          ),
        if (_status == 'pronta' && _falas.isEmpty)
          const Padding(padding: EdgeInsets.all(32), child: Text('Nenhuma fala foi reconhecida.', textAlign: TextAlign.center)),
        if (a != null) ...[
          _titulo('Resumo'),
          Text('${a['resumo']}'),
          if (_lista('decisoes').isNotEmpty) ...[_titulo('Decisões'), for (final d in _lista('decisoes')) Text('• $d')],
          if (_acoes.isNotEmpty) ...[
            _titulo('Ações'),
            for (final x in _acoes) Text('• ${x['acao']}\n   ${x['responsavel']} · prazo: ${x['prazo']}'),
          ],
          if (_lista('pendencias').isNotEmpty) ...[_titulo('Pendências'), for (final d in _lista('pendencias')) Text('• $d')],
        ],
        if (_falas.isNotEmpty) ...[
          _titulo('Conversa'),
          for (final f in _falas)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text.rich(TextSpan(children: [
                TextSpan(text: '${_hora('${f['hora']}')}  ${f['nome']}: ', style: const TextStyle(fontWeight: FontWeight.bold)),
                TextSpan(text: '${f['texto']}'),
              ])),
            ),
          const Text('Texto gerado por IA. Confira nomes, números e prazos.',
              style: TextStyle(fontSize: 12, color: Colors.white60)),
        ],
      ]),
      bottomNavigationBar: _falas.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                        onPressed: _compartilharTexto, icon: const Icon(Icons.share), label: const Text('Enviar texto')),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _pdf ? null : _compartilharPdf,
                      style: FilledButton.styleFrom(foregroundColor: Colors.black),
                      icon: const Icon(Icons.picture_as_pdf),
                      label: Text(_pdf ? 'Gerando…' : 'Enviar PDF'),
                    ),
                  ),
                ]),
              ),
            ),
    );
  }
}
