import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../main.dart';
import '../services/api.dart';
import '../services/salvos.dart';
import 'conversa_screen.dart';

/// Lista das gravações: ouvir, ler em texto e compartilhar em PDF.
class GravacoesScreen extends StatefulWidget {
  const GravacoesScreen({super.key, this.frequenciaId, this.comIa = false});

  /// Sem frequência: mostra só as conversas salvas no celular.
  final int? frequenciaId;

  /// Com a IA ligada, tocar na gravação abre o texto; sem ela, toca o áudio.
  final bool comIa;

  @override
  State<GravacoesScreen> createState() => _GravacoesScreenState();
}

class _GravacoesScreenState extends State<GravacoesScreen> {
  List<Map<String, dynamic>> _lista = [];
  List<Map<String, dynamic>> _salvas = [];
  bool _carregando = true;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    setState(() => _carregando = true);
    try {
      if (widget.frequenciaId != null) _lista = await Api.i.gravacoes(widget.frequenciaId!);
    } catch (e) {
      if (mounted) aviso(context, e is ApiErro ? e.mensagem : 'Sem conexão. Mostrando as conversas salvas no celular.');
    }
    try {
      final noServidor = _lista.map(Salvos.chave).toSet();
      _salvas = (await Salvos.listar()).where((g) => !noServidor.contains(Salvos.chave(g))).toList();
    } catch (_) {}
    if (mounted) setState(() => _carregando = false);
  }

  String _data(String? utc) {
    if (utc == null) return 'em andamento';
    final d = DateTime.tryParse('${utc.replaceFirst(' ', 'T')}Z')?.toLocal();
    if (d == null) return utc;
    String dois(int n) => n.toString().padLeft(2, '0');
    return '${dois(d.day)}/${dois(d.month)} ${dois(d.hour)}:${dois(d.minute)}';
  }

  Future<void> _ouvir(int id) async {
    try {
      final url = await Api.i.linkAudio(id);
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (e) {
      if (mounted) aviso(context, e is ApiErro ? e.mensagem : 'Não foi possível abrir o áudio.');
    }
  }

  void _abrir(Map<String, dynamic> g, bool salva) => Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => ConversaScreen(inicial: g, salva: salva)))
      .then((_) => _carregar());

  Widget _linha(Map<String, dynamic> g, bool salva) {
    final pronta = g['fim'] != null;
    final pessoas = List<String>.from(g['participantes'] ?? const []);
    return ListTile(
      leading: Icon(salva ? Icons.phone_android : widget.comIa ? Icons.article : Icons.audiotrack, color: corDestaque),
      title: Text('${_data(g['inicio'] as String?)} → ${_data(g['fim'] as String?)}'),
      subtitle: Text(salva ? '${g['frequencia']} · ${pessoas.join(', ')}' : 'Por ${g['iniciada_por']} · ${pessoas.join(', ')}'),
      onTap: !pronta
          ? null
          : salva || widget.comIa
              ? () => _abrir(g, salva)
              : () => _ouvir(g['id'] as int),
      trailing: !pronta
          ? const Text('gravando', style: TextStyle(color: Colors.redAccent))
          : salva
              ? const Icon(Icons.chevron_right)
              : IconButton(tooltip: 'Ouvir', icon: const Icon(Icons.play_circle), onPressed: () => _ouvir(g['id'] as int)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.frequenciaId == null ? 'Conversas salvas' : 'Gravações')),
      body: RefreshIndicator(
        onRefresh: _carregar,
        child: _carregando && _lista.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : ListView(children: [
                if (_lista.isEmpty && _salvas.isEmpty) ...const [
                  SizedBox(height: 120),
                  Text('Nenhuma gravação ainda.\nNa tela do rádio, toque em "Gravar".',
                      textAlign: TextAlign.center, style: TextStyle(color: Colors.white60)),
                ],
                for (final g in _lista) _linha(g, false),
                if (_salvas.isNotEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 20, 16, 4),
                    child: Text('Salvas neste celular', style: TextStyle(color: Colors.white60)),
                  ),
                for (final g in _salvas) _linha(g, true),
              ]),
      ),
    );
  }
}
