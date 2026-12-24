import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';

class ApiErro implements Exception {
  final String mensagem;
  final int status;
  ApiErro(this.mensagem, this.status);
  @override
  String toString() => mensagem;
}

class Usuario {
  final String matricula;
  final String nome;
  Usuario(this.matricula, this.nome);
  factory Usuario.fromJson(Map<String, dynamic> j) =>
      Usuario(j['matricula'] as String, j['nome'] as String);
}

/// Conversa com o servidor e guarda a sessão no celular.
class Api {
  Api._();
  static final Api i = Api._();

  String? _token;
  Usuario? usuario;
  String apkUrl = '';

  bool get logado => _token != null;

  Future<void> carregarSessao() async {
    final p = await SharedPreferences.getInstance();
    _token = p.getString('token');
    final m = p.getString('matricula');
    final n = p.getString('nome');
    if (m != null && n != null) usuario = Usuario(m, n);
    if (_token != null) {
      try {
        final r = await _get('/eu');
        usuario = Usuario.fromJson(r['usuario']);
        apkUrl = (r['apkUrl'] ?? '') as String;
      } on ApiErro catch (e) {
        if (e.status == 401) await _limpar();
      } catch (_) {
        // sem internet: continua logado com os dados salvos
      }
    }
  }

  Future<void> cadastrar(String matricula, String nome, String pin) async {
    final r = await _post('/cadastro', {'matricula': matricula, 'nome': nome, 'pin': pin});
    _token = r['token'] as String;
    usuario = Usuario.fromJson(r['usuario']);
    final p = await SharedPreferences.getInstance();
    await p.setString('token', _token!);
    await p.setString('matricula', usuario!.matricula);
    await p.setString('nome', usuario!.nome);
    try {
      apkUrl = ((await _get('/eu'))['apkUrl'] ?? '') as String;
    } catch (_) {}
  }

  Future<void> sair() async {
    try {
      await _post('/sair', {});
    } catch (_) {}
    await _limpar();
  }

  Future<void> _limpar() async {
    _token = null;
    usuario = null;
    final p = await SharedPreferences.getInstance();
    await p.remove('token');
    await p.remove('frequencias');
  }

  // ---- frequências ----
  Future<List<Map<String, dynamic>>> frequencias() async {
    final lista = List<Map<String, dynamic>>.from((await _get('/frequencias'))['frequencias']);
    final p = await SharedPreferences.getInstance();
    await p.setString('frequencias', jsonEncode(lista)); // para mostrar sem internet
    return lista;
  }

  Future<List<Map<String, dynamic>>> frequenciasSalvas() async {
    final t = (await SharedPreferences.getInstance()).getString('frequencias');
    return t == null ? [] : List<Map<String, dynamic>>.from(jsonDecode(t));
  }

  Future<Map<String, dynamic>> criarFrequencia(String nome) => _post('/frequencias', {'nome': nome});

  Future<Map<String, dynamic>> entrarComCodigo(String codigo) =>
      _post('/frequencias/entrar', {'codigo': codigo});

  Future<Map<String, dynamic>> frequencia(int id) => _get('/frequencias/$id');

  Future<void> adicionarMembro(int id, String matricula) =>
      _post('/frequencias/$id/membros', {'matricula': matricula});

  Future<void> removerMembro(int id, String matricula) =>
      _send('DELETE', '/frequencias/$id/membros/${Uri.encodeComponent(matricula)}');

  Future<Map<String, dynamic>> tokenAudio(int id) => _post('/frequencias/$id/token', {});

  // ---- gravação ----
  Future<void> iniciarGravacao(int id) => _post('/frequencias/$id/gravacao/iniciar', {});
  Future<int?> pararGravacao(int id) async =>
      (await _post('/frequencias/$id/gravacao/parar', {}))['id'] as int?;

  Future<List<Map<String, dynamic>>> gravacoes(int id) async =>
      List<Map<String, dynamic>>.from((await _get('/frequencias/$id/gravacoes'))['gravacoes']);

  Future<String> linkAudio(int gid) async => (await _get('/gravacoes/$gid/audio'))['url'] as String;

  /// Texto e resumo da conversa.
  Future<Map<String, dynamic>> conversa(int gid, {bool tentar = false}) =>
      _get('/gravacoes/$gid${tentar ? '?tentar=1' : ''}');

  /// Baixa o PDF de alinhamento e guarda no celular.
  Future<void> baixarAlinhamento(int gid, File destino) async {
    final r = await http
        .get(Uri.parse('$servidorUrl/gravacoes/$gid/alinhamento.pdf'), headers: _headers())
        .timeout(const Duration(minutes: 3));
    if (r.statusCode != 200) throw _erroDe(r);
    await destino.writeAsBytes(r.bodyBytes);
  }

  String linkConvite(String codigo) => '$servidorUrl/convite/$codigo';

  // ---- HTTP ----
  Map<String, String> _headers() => {
        'Content-Type': 'application/json',
        if (_token != null) 'Authorization': 'Bearer $_token',
      };

  Future<Map<String, dynamic>> _get(String caminho) => _send('GET', caminho);
  Future<Map<String, dynamic>> _post(String caminho, Map body) => _send('POST', caminho, body);

  Future<Map<String, dynamic>> _send(String metodo, String caminho, [Map? body]) async {
    final req = http.Request(metodo, Uri.parse('$servidorUrl$caminho'))..headers.addAll(_headers());
    if (body != null) req.body = jsonEncode(body);
    final resp = await http.Response.fromStream(
        await req.send().timeout(const Duration(seconds: 20)));
    if (resp.statusCode >= 400) throw _erroDe(resp);
    if (resp.body.isEmpty) return {};
    return Map<String, dynamic>.from(jsonDecode(utf8.decode(resp.bodyBytes)));
  }

  ApiErro _erroDe(http.Response r) {
    try {
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      return ApiErro((j['erro'] ?? 'Erro ${r.statusCode}') as String, r.statusCode);
    } catch (_) {
      return ApiErro('Erro ${r.statusCode} no servidor', r.statusCode);
    }
  }
}
