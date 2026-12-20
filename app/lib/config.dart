/// Endereço do servidor (pasta server/), SEM barra no final.
/// Para testar em casa, use o IP do seu computador na rede, ex.:
///   http://192.168.0.10:3000
const String servidorUrl = 'https://radio-ptt.onrender.com';

/// Link direto de download do APK (GitHub), usado nos convites.
const String apkUrlPadrao =
    'https://github.com/vianajackson1304-sudo/radio-ptt/releases/latest/download/radio-ptt.apk';

/// Nome que aparece no app.
const String nomeApp = 'Rádio PTT';

/// Tempo máximo de uma transmissão, como num rádio de verdade.
const Duration tempoMaximoTransmissao = Duration(seconds: 60);
