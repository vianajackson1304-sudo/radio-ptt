import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../main.dart';
import '../services/api.dart';

/// Lista das gravações: ouvir e gerar o alinhamento em PDF.
class GravacoesScreen extends StatefulWidget {
  const GravacoesScreen({super.key, required this.frequenciaId});
  final int frequenciaId;

  @override
  State<GravacoesScreen> createState() => _GravacoesScreenState();
}

class _GravacoesScreenState extends State<GravacoesScreen> {
  List<Map<String, dynamic>> _lista = [];
  bool _carregando = true;
  int? _gerando;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    setState(() => _carregando = true);
    try {
      _lista = await Api.i.gravacoes(widget.frequenciaId);
    } catch (e) {
      if (mounted) aviso(context, '$e');
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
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
      if (mounted) aviso(context, '$e');
    }
  }

  Future<void> _pdf(int id) async {
    setState(() => _gerando = id);
    try {
      final caminho = await Api.i.baixarAlinhamento(id);
      await Share.shareXFiles([XFile(caminho, mimeType: 'application/pdf')], text: 'Alinhamento da equipe');
      _carregar();
    } catch (e) {
      if (mounted) aviso(context, '$e');
    } finally {
      if (mounted) setState(() => _gerando = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Gravações')),
      body: RefreshIndicator(
        onRefresh: _carregar,
        child: _carregando && _lista.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : _lista.isEmpty
                ? ListView(children: const [
                    SizedBox(height: 120),
                    Text('Nenhuma gravação ainda.\nNa tela do rádio, toque em "Gravar".',
                        textAlign: TextAlign.center, style: TextStyle(color: Colors.white60)),
                  ])
                : ListView.separated(
                    itemCount: _lista.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final g = _lista[i];
                      final id = g['id'] as int;
                      final pronta = g['fim'] != null;
                      final pessoas = List<String>.from(g['participantes'] ?? const []);
                      return ListTile(
                        title: Text('${_data(g['inicio'] as String?)} → ${_data(g['fim'] as String?)}'),
                        subtitle: Text('Por ${g['iniciada_por']} · ${pessoas.join(', ')}'),
                        trailing: !pronta
                            ? const Text('gravando', style: TextStyle(color: Colors.redAccent))
                            : Row(mainAxisSize: MainAxisSize.min, children: [
                                IconButton(
                                  tooltip: 'Ouvir',
                                  icon: const Icon(Icons.play_circle),
                                  onPressed: () => _ouvir(id),
                                ),
                                _gerando == id
                                    ? const Padding(
                                        padding: EdgeInsets.all(12),
                                        child: SizedBox(
                                            width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                                      )
                                    : IconButton(
                                        tooltip: 'Alinhamento em PDF',
                                        icon: const Icon(Icons.picture_as_pdf),
                                        onPressed: () => _pdf(id),
                                      ),
                              ]),
                      );
                    },
                  ),
      ),
    );
  }
}
