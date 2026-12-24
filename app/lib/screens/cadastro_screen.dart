import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../main.dart';
import '../services/api.dart';
import 'frequencias_screen.dart';

/// Cadastro com matrícula, nome e PIN de 4 números.
/// Depois do primeiro acesso o app fica logado.
class CadastroScreen extends StatefulWidget {
  const CadastroScreen({super.key});

  @override
  State<CadastroScreen> createState() => _CadastroScreenState();
}

class _CadastroScreenState extends State<CadastroScreen> {
  final _form = GlobalKey<FormState>();
  final _matricula = TextEditingController(text: Api.i.usuario?.matricula);
  final _nome = TextEditingController(text: Api.i.usuario?.nome);
  final _codigo = TextEditingController();
  final _pin = TextEditingController();
  bool _enviando = false;

  Future<void> _entrar() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _enviando = true);
    try {
      await Api.i.cadastrar(_matricula.text.trim(), _nome.text.trim(), _pin.text.trim());
      final codigo = _codigo.text.trim();
      if (codigo.isNotEmpty) {
        try {
          final f = await Api.i.entrarComCodigo(codigo);
          await Api.i.lembrarFrequencia(f['id'] as int);
        } catch (e) {
          if (mounted) aviso(context, e is ApiErro ? e.mensagem : 'Não foi possível entrar na frequência agora.');
        }
      }
      FrequenciasScreen.abrirAoCarregar = true;
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const FrequenciasScreen()),
      );
    } catch (e) {
      if (mounted) aviso(context, e is ApiErro ? e.mensagem : 'Sem conexão com o servidor.');
    } finally {
      if (mounted) setState(() => _enviando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Form(
              key: _form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(Icons.settings_input_antenna, size: 72, color: corDestaque),
                  const SizedBox(height: 12),
                  Text(nomeApp,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  const Text('Cadastre-se uma vez e fique conectado à sua equipe.',
                      textAlign: TextAlign.center, style: TextStyle(color: Colors.white70)),
                  const SizedBox(height: 32),
                  TextFormField(
                    controller: _matricula,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(labelText: 'Matrícula', prefixIcon: Icon(Icons.badge)),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Informe a matrícula' : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _nome,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(labelText: 'Nome', prefixIcon: Icon(Icons.person)),
                    validator: (v) => (v == null || v.trim().isEmpty) ? 'Informe seu nome' : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _pin,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    maxLength: 4,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(
                      labelText: 'PIN (4 números)',
                      helperText: 'Crie um PIN no primeiro acesso. Use o mesmo se trocar de celular.',
                      prefixIcon: Icon(Icons.lock),
                    ),
                    validator: (v) => (v == null || v.length != 4) ? 'O PIN tem 4 números' : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _codigo,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'Código da equipe (se tiver)',
                      helperText: 'Está no convite. Com ele você já entra na frequência da equipe.',
                      prefixIcon: Icon(Icons.groups),
                    ),
                  ),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _enviando ? null : _entrar,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      foregroundColor: Colors.black,
                    ),
                    child: _enviando
                        ? const Text('Entrando… pode levar até 1 minuto')
                        : const Text('Entrar', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 40),
                  const Text(
                    creditos,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white54, fontSize: 13, letterSpacing: .3),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
