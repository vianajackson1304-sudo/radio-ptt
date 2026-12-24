# Rádio PTT – rádio da equipe no celular

App de rádio (aperte e fale) para equipes de até 5 pessoas por frequência,
pela internet (4G/5G ou Wi‑Fi).

**O que o app faz**

- Cadastro com **matrícula, nome e PIN** de 4 números. Depois disso o app fica logado.
- **Frequências** de até 5 pessoas, com código de 6 letras.
- **PTT**: segure o botão para falar, solte para ouvir. Se alguém já estiver falando, o canal fica ocupado (ninguém atropela a fala). Cada fala dura no máximo 60 s.
- **Modo travado**: um toque começa a falar, outro toque para (útil com as mãos ocupadas).
- **Adicionar pessoas** a qualquer momento, pela matrícula, ou mandar **convite** pelo WhatsApp com o link do app e o código.
- **Gravar a conversa**: todo mundo na frequência vê o aviso vermelho "GRAVANDO".
- **Alinhamento em PDF**: o servidor transcreve a gravação e gera um PDF com resumo, decisões, ações (com responsável e prazo), pendências e a transcrição completa.

---

## Como as peças se conectam

```
Celulares (app Flutter)
   │  cadastro, frequências, PDF          │  voz ao vivo
   ▼                                      ▼
Servidor (pasta server/)  ───────►  LiveKit (áudio em tempo real)
   │                                      │ gravação
   ▼                                      ▼
Banco SQLite                     Armazenamento (R2/S3)
   │
   └── transcrição (OpenAI) + alinhamento (Claude) → PDF
```

---

## Passo 1 – Conta no LiveKit (voz ao vivo)

1. Crie uma conta grátis em **livekit.io** (LiveKit Cloud) e um projeto.
2. Em *Settings > Keys*, copie: **URL** (começa com `wss://`), **API Key** e **API Secret**.

## Passo 2 – Subir o servidor

Precisa de **Node.js 22.13 ou mais novo**.

```bash
cd server
cp .env.example .env      # abra o .env e preencha
npm install
npm start
```

Para colocar na internet, você pode usar Render, Railway, Fly.io ou uma VPS.
Configure as mesmas variáveis do `.env` no painel do serviço.
Teste abrindo `https://SEU-SERVIDOR/saude` no navegador. Deve aparecer `{"ok":true,...}`.

> Guarde o arquivo `radio.db`. É nele que ficam cadastros e frequências.
> Em serviços como Render, use um disco persistente.

## Passo 3 – Apontar o app para o servidor

Abra `app/lib/config.dart` e troque `servidorUrl` pelo endereço do seu servidor.
Se quiser, troque também o nome do app em `nomeApp` e em
`app/configuracao_nativa/configurar_plataformas.py` (`NOME_APP`).

## Passo 4 – Gerar o APK sem instalar nada (GitHub)

1. Crie uma conta no **github.com** e um repositório novo (ex.: `radio-ptt`).
2. Envie esta pasta inteira para o repositório (pelo site: *Add file > Upload files*).
3. Abra a aba **Actions**. O robô **"Gerar APK"** roda sozinho (uns 10 minutos).
4. Quando terminar, o APK aparece em **Releases**. O link fixo de download fica assim:
   `https://github.com/SEU-USUARIO/radio-ptt/releases/latest/download/radio-ptt.apk`
5. Cole esse link em `APK_URL` no `.env` do servidor e reinicie o servidor.
   A partir daí, o botão **Convidar** do app manda esse link para a equipe.

**Importante:**

- O link de download só funciona para todos se o repositório for **público**.
  Se quiser deixar o repositório privado, baixe o APK e coloque o arquivo em
  `server/publico/radio-ptt.apk`. Depois use
  `APK_URL=https://SEU-SERVIDOR/download/radio-ptt.apk`.
- **Chave de assinatura (recomendado):** sem ela, cada versão nova do APK obriga
  a desinstalar a anterior. Crie a chave uma vez, num computador com Java:
  ```bash
  keytool -genkey -v -keystore chave.jks -keyalg RSA -keysize 2048 -validity 10000 -alias radioptt
  base64 -w0 chave.jks > chave.txt
  ```
  No GitHub, vá em *Settings > Secrets and variables > Actions* e crie:
  `KEYSTORE_BASE64` (conteúdo do chave.txt), `KEYSTORE_SENHA` (a senha que você criou) e
  `KEY_ALIAS` (`radioptt`). **Guarde o chave.jks em local seguro.** Sem ele não dá para atualizar o app.

## Passo 5 – Instalar na equipe (Android)

Mande o convite pelo app. A pessoa abre o link, baixa, permite
"instalar apps desta fonte", faz o cadastro e entra com o código.

## iPhone

O código já está pronto para iOS, mas a Apple não permite instalar por link.
É preciso um Mac com Xcode, uma conta **Apple Developer** (US$ 99/ano) e
distribuir pelo **TestFlight**. Num Mac:

```bash
cd app
flutter create --platforms=ios --org br.com.radioptt --project-name radio_ptt .
python3 configuracao_nativa/configurar_plataformas.py
flutter build ipa
```

## Gravação, texto e PDF

O próprio servidor grava: ele entra na frequência como participante invisível e guarda cada fala
com o nome de quem falou. Para virar texto e resumo, crie uma chave grátis em
**console.groq.com/keys** e cole em `GROQ_API_KEY` no Render. Sem a chave, o áudio é gravado, mas não vira texto.

No plano grátis do Render, o que está no servidor (cadastros, gravações e textos) se perde quando
ele reinicia. O app guarda no celular os textos e PDFs que a pessoa já abriu.

## Rádio sem internet

Na tela **Frequências**, toque em **Rádio sem internet**. Todos precisam estar no mesmo Wi-Fi ou
no roteador Wi-Fi (hotspot) de um dos celulares, e no mesmo canal. O alcance é o do Wi-Fi, e a voz
não é criptografada pelo app nesse modo.

**Atenção à lei (LGPD):** avise a equipe que as conversas podem ser gravadas. O app
mostra o aviso "GRAVANDO" para todos, mas a regra de uso deve estar combinada por escrito.

## Testar no seu computador (para desenvolvedores)

```bash
cd app
flutter create --platforms=android,ios --org br.com.radioptt --project-name radio_ptt .
python3 configuracao_nativa/configurar_plataformas.py
flutter pub get
flutter run
```

## Próximas melhorias sugeridas

- Continuar transmitindo/ouvindo com a tela bloqueada no Android (serviço em primeiro plano).
- Botão PTT físico: usar o botão de volume ou um botão Bluetooth.
- Mensagens de texto e histórico de áudios por frequência.
- Painel web do gestor.
