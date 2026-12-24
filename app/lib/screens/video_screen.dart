import 'package:flutter/material.dart';
import 'package:livekit_client/livekit_client.dart';

import '../main.dart';
import '../services/radio_service.dart';

/// Chamada de vídeo dentro da frequência. Usa a mesma conexão do rádio.
class VideoScreen extends StatefulWidget {
  const VideoScreen({super.key, required this.radio, required this.titulo});
  final RadioService radio;
  final String titulo;

  @override
  State<VideoScreen> createState() => _VideoScreenState();
}

class _VideoScreenState extends State<VideoScreen> {
  RadioService get _r => widget.radio;

  @override
  void initState() {
    super.initState();
    _r.addListener(_atualizar);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final erro = await _r.entrarNoVideo();
      if (erro != null && mounted) aviso(context, erro);
    });
  }

  void _atualizar() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _r.removeListener(_atualizar);
    _r.sairDoVideo();
    super.dispose();
  }

  Widget _quadro(Participant p) {
    final v = _r.videoDe(p);
    final eu = p is LocalParticipant;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        color: Colors.white10,
        child: Stack(fit: StackFit.expand, children: [
          if (v != null)
            VideoTrackRenderer(v, key: ValueKey('${p.sid}-${v.sid}'), fit: VideoViewFit.cover)
          else
            const Icon(Icons.videocam_off, size: 48, color: Colors.white24),
          Positioned(
            left: 8,
            bottom: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(_r.microfoneAberto(p) ? Icons.mic : Icons.mic_off, size: 14),
                const SizedBox(width: 4),
                Text(eu ? 'Você' : p.name),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _botao(IconData i, String dica, VoidCallback f, {Color? cor}) => IconButton.filled(
        tooltip: dica,
        iconSize: 28,
        padding: const EdgeInsets.all(14),
        style: IconButton.styleFrom(backgroundColor: cor ?? Colors.white24, foregroundColor: Colors.white),
        onPressed: f,
        icon: Icon(i),
      );

  @override
  Widget build(BuildContext context) {
    final pessoas = _r.conectados;
    return Scaffold(
      appBar: AppBar(title: Text('Vídeo · ${widget.titulo}')),
      body: Column(children: [
        if (_r.gravando)
          Container(
            width: double.infinity,
            color: Colors.red.shade700,
            padding: const EdgeInsets.all(6),
            child: const Text('● GRAVANDO O ÁUDIO', textAlign: TextAlign.center),
          ),
        Expanded(
          child: GridView.count(
            padding: const EdgeInsets.all(8),
            crossAxisCount: pessoas.length <= 2 ? 1 : 2,
            childAspectRatio: pessoas.length <= 2 ? 4 / 3 : 3 / 4,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            children: [for (final p in pessoas) _quadro(p)],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _botao(_r.transmitindo ? Icons.mic : Icons.mic_off, 'Microfone', _r.alternarMicrofoneVideo),
              _botao(_r.cameraLigada ? Icons.videocam : Icons.videocam_off, 'Câmera', _r.alternarCamera),
              _botao(Icons.cameraswitch, 'Virar câmera', _r.virarCamera),
              _botao(Icons.call_end, 'Sair do vídeo', () => Navigator.pop(context), cor: Colors.red),
            ]),
          ),
        ),
      ]),
    );
  }
}
