import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Conversas e PDFs guardados no celular, para abrir mesmo sem internet.
class Salvos {
  static Future<Directory> _pasta() async {
    final base = await getApplicationDocumentsDirectory();
    return Directory('${base.path}/conversas').create(recursive: true);
  }

  static String chave(Map<String, dynamic> g) =>
      '${'${g['inicio']}'.replaceAll(RegExp(r'[^0-9]'), '')}-${g['id']}';

  static Future<void> guardar(Map<String, dynamic> g) async {
    final p = await _pasta();
    await File('${p.path}/${chave(g)}.json').writeAsString(jsonEncode(g));
  }

  static Future<File> pdf(Map<String, dynamic> g) async =>
      File('${(await _pasta()).path}/Alinhamento-${chave(g)}.pdf');

  static Future<List<Map<String, dynamic>>> listar() async {
    final lista = <Map<String, dynamic>>[];
    await for (final f in (await _pasta()).list()) {
      if (f is! File || !f.path.endsWith('.json')) continue;
      try {
        lista.add(Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map));
      } catch (_) {}
    }
    lista.sort((a, b) => '${b['inicio']}'.compareTo('${a['inicio']}'));
    return lista;
  }
}
