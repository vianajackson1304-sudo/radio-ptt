import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../config.dart';
import '../main.dart';
import '../services/api.dart';
import 'cadastro_screen.dart';
import 'radio_local_screen.dart';
import 'radio_screen.dart';

/// Lista das frequências da pessoa, criar nova e entrar com código.
class FrequenciasScreen extends StatefulWidget {
  const FrequenciasScreen({super.key});

  /// Ao abrir o app (ou logo depois do cadastro), já entra na frequência da pessoa.
  static bool abrirAoCarregar = true;

  @override
  State<FrequenciasScreen> createState() => _FrequenciasScreenState();
}

class _FrequenciasScreenState extends State<FrequenciasScreen> {
  List<Map<String, dynamic>> _lista = [];
  bool _carregando = true;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    if (_lista.isEmpty) _lista = await Api.i.frequenciasSalvas();
    if (!mounted) return;
    setState(() => _carregando = true);
    try {
      _lista = await Api.i.frequencias();
      if (mounted && FrequenciasScreen.abrirAoCarregar) {
        FrequenciasScreen.abrirAoCarregar = false;
        final ids = [for (final f in _lista) f['id'] as int];
        final ultima = Api.i.ultimaFrequencia;
        if (ids.contains(ultima)) {
          _abrir(ultima!);
        } else if (ids.length == 1) {
          _abrir(ids.first);
        }
      }
    } catch (e) {
      if (e is ApiErro && e.status == 401) return _sair();
      if (mounted) {
        aviso(context, e is ApiErro ? e.mensagem : 'Sem conexão. Você ainda pode usar o "Rádio sem internet".');
      }
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
  }

  Future<String?> _perguntar(String titulo, String rotulo, {bool maiusculas = false}) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(titulo),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: maiusculas ? TextCapitalization.characters : TextCapitalization.sentences,
          decoration: InputDecoration(labelText: rotulo),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('OK')),
        ],
      ),
    );
  }

  Future<void> _criar() async {
    final nome = await _perguntar('Nova frequência', 'Nome (ex.: Equipe Campo 1)');
    if (nome == null || nome.isEmpty) return;
    try {
      final f = await Api.i.criarFrequencia(nome);
      await _carregar();
      _abrir(f['id'] as int);
    } catch (e) {
      if (mounted) aviso(context, '$e');
    }
  }

  Future<void> _entrarComCodigo() async {
    final codigo = await _perguntar('Entrar com código', 'Código de 6 letras', maiusculas: true);
    if (codigo == null || codigo.isEmpty) return;
    try {
      final f = await Api.i.entrarComCodigo(codigo);
      await _carregar();
      _abrir(f['id'] as int);
    } catch (e) {
      if (mounted) aviso(context, '$e');
    }
  }

  void _abrir(int id) {
    if (!mounted) return;
    FrequenciasScreen.abrirAoCarregar = false; // se voltar para a lista, fica na lista
    Api.i.lembrarFrequencia(id);
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => RadioScreen(frequenciaId: id)))
        .then((_) => _carregar());
  }

  Future<void> _semInternet() async {
    final canal = await _perguntar('Rádio sem internet', 'Canal (ex.: 333), igual para todos', maiusculas: true);
    if (canal == null || canal.isEmpty || !mounted) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => RadioLocalScreen(canal: canal)));
  }

  /// Códigos no convite, para quem chega não ficar perdido.
  String _codigos() {
    if (_lista.isEmpty) return '';
    final linhas = _lista.map((f) => '• ${f['nome']}: ${f['codigo']}').join('\n');
    return 'No cadastro, preencha o "Código da equipe" para já entrar na frequência:\n$linhas\n\n';
  }

  void _convidarParaApp() {
    Share.share(
      'Baixe o $nomeApp para falar com a equipe pelo rádio do celular:\n'
      '$apkUrlPadrao\n\n'
      '${_codigos()}'
      'Depois de baixar: abra o arquivo, permita "instalar desta fonte" e toque em Instalar. '
      'Se aparecer aviso do Play Protect, toque em "Mais detalhes" > "Instalar mesmo assim".',
    );
  }

  Future<void> _sair() async {
    await Api.i.sair();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const CadastroScreen()),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final u = Api.i.usuario;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Frequências'),
        actions: [
          IconButton(tooltip: 'Enviar o app para a equipe', icon: const Icon(Icons.share), onPressed: _convidarParaApp),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'sair') _sair();
            },
            itemBuilder: (_) => [
              PopupMenuItem(enabled: false, child: Text('${u?.nome ?? ''} · ${u?.matricula ?? ''}')),
              const PopupMenuItem(
                enabled: false,
                child: Text('$nomeApp · $creditos', style: TextStyle(fontSize: 12)),
              ),
              const PopupMenuItem(value: 'sair', child: Text('Sair da conta')),
            ],
          ),
        ],
      ),
      body: Column(children: [
        if (_carregando) ...const [
          LinearProgressIndicator(),
          Padding(
            padding: EdgeInsets.all(12),
            child: Text('Conectando ao servidor… a primeira vez do dia pode levar até 1 minuto.',
                textAlign: TextAlign.center, style: TextStyle(color: Colors.white70)),
          ),
        ],
        Expanded(
          child: RefreshIndicator(
        onRefresh: _carregar,
        child: _carregando && _lista.isEmpty
            ? const SizedBox.expand()
            : _lista.isEmpty
                ? ListView(children: const [
                    SizedBox(height: 120),
                    Icon(Icons.radio, size: 64, color: Colors.white24),
                    SizedBox(height: 12),
                    Text('Você ainda não está em nenhuma frequência.\nCrie uma ou entre com um código.',
                        textAlign: TextAlign.center, style: TextStyle(color: Colors.white60)),
                  ])
                : ListView.separated(
                    itemCount: _lista.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final f = _lista[i];
                      return ListTile(
                        leading: const CircleAvatar(
                          backgroundColor: corDestaque,
                          child: Icon(Icons.settings_input_antenna, color: Colors.black),
                        ),
                        title: Text(f['nome'] as String, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text('Código ${f['codigo']} · ${f['total']} pessoa(s)'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _abrir(f['id'] as int),
                      );
                    },
                  ),
          ),
        ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                onPressed: _semInternet,
                icon: const Icon(Icons.wifi_tethering),
                label: const Text('Rádio sem internet (Wi-Fi local)'),
              ),
            ),
            Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _entrarComCodigo,
                icon: const Icon(Icons.vpn_key),
                label: const Text('Entrar com código'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                onPressed: _criar,
                style: FilledButton.styleFrom(foregroundColor: Colors.black),
                icon: const Icon(Icons.add),
                label: const Text('Nova frequência'),
              ),
            ),
            ]),
          ]),
        ),
      ),
    );
  }
}
