import 'package:flutter/material.dart';

import 'config.dart';
import 'screens/cadastro_screen.dart';
import 'screens/frequencias_screen.dart';
import 'services/api.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Api.i.carregarSessao();
  runApp(const RadioApp());
}

const corDestaque = Color(0xFFFFB300);

class RadioApp extends StatelessWidget {
  const RadioApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: nomeApp,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: corDestaque,
          brightness: Brightness.dark,
          primary: corDestaque,
        ),
        scaffoldBackgroundColor: const Color(0xFF121212),
        inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
      ),
      home: Api.i.logado ? const FrequenciasScreen() : const CadastroScreen(),
    );
  }
}

/// Mostra uma mensagem rápida na parte de baixo da tela.
void aviso(BuildContext context, String texto) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(texto)));
}
