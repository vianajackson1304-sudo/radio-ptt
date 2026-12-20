// Servidor do app Rádio PTT
// Cadastro (matrícula + nome + PIN), frequências de até 5 pessoas,
// tokens de áudio (LiveKit), gravação, alinhamento em PDF e página de convite.

import 'dotenv/config';
import crypto from 'node:crypto';
import express from 'express';
import {
  AccessToken, RoomServiceClient, EgressClient,
  EncodedFileOutput, EncodedFileType, S3Upload,
} from 'livekit-server-sdk';
import { db } from './db.js';
import {
  gravacaoConfigurada, s3Config, linkDoAudio,
  transcrever, gerarAlinhamento, gerarPdf,
} from './alinhamento.js';

// Limpa espaços e quebras de linha que entram ao colar os valores.
const limpar = (v) => (v || '').replace(/\s+/g, '');
let LIVEKIT_URL = limpar(process.env.LIVEKIT_URL);
if (LIVEKIT_URL && !/^wss?:\/\//.test(LIVEKIT_URL)) {
  LIVEKIT_URL = `wss://${LIVEKIT_URL.replace(/^https?:\/\//, '')}`;
}
const LIVEKIT_API_KEY = limpar(process.env.LIVEKIT_API_KEY);
const LIVEKIT_API_SECRET = limpar(process.env.LIVEKIT_API_SECRET);

const {
  MAX_PESSOAS = '10',
  APK_URL = '',            // link de download do APK (GitHub Releases)
  NOME_APP = 'Rádio PTT',
  PORT = '3000',
} = process.env;

if (!LIVEKIT_URL || !LIVEKIT_API_KEY || !LIVEKIT_API_SECRET) {
  console.error('Faltam LIVEKIT_URL, LIVEKIT_API_KEY ou LIVEKIT_API_SECRET no .env');
  process.exit(1);
}

const maxPessoas = Number(MAX_PESSOAS) || 10;
const lkHttp = LIVEKIT_URL.replace(/^ws/, 'http');
const salas = new RoomServiceClient(lkHttp, LIVEKIT_API_KEY, LIVEKIT_API_SECRET);
const egress = new EgressClient(lkHttp, LIVEKIT_API_KEY, LIVEKIT_API_SECRET);

const sala = (id) => `freq-${id}`;

// ---------- utilidades ----------
function hashPin(pin) {
  const sal = crypto.randomBytes(16).toString('hex');
  return `${sal}:${crypto.scryptSync(pin, sal, 32).toString('hex')}`;
}
function pinConfere(pin, guardado) {
  const [sal, hash] = guardado.split(':');
  const teste = crypto.scryptSync(pin, sal, 32);
  return crypto.timingSafeEqual(teste, Buffer.from(hash, 'hex'));
}
function novoCodigo() {
  const letras = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  let c = '';
  for (let i = 0; i < 6; i++) c += letras[crypto.randomInt(letras.length)];
  return c;
}
const erro = (res, status, msg) => res.status(status).json({ erro: msg });

// limite de tentativas por IP (evita chute de PIN)
const tentativas = new Map();
function bloqueado(ip) {
  const agora = Date.now();
  const lista = (tentativas.get(ip) || []).filter((t) => agora - t < 60_000);
  tentativas.set(ip, lista);
  return lista.length >= 10;
}
const registrarFalha = (ip) => tentativas.set(ip, [...(tentativas.get(ip) || []), Date.now()]);

// ---------- app ----------
const app = express();
app.set('trust proxy', 1);
app.use(express.json({ limit: '20kb' }));

function autenticar(req, res, next) {
  const token = (req.headers.authorization || '').replace(/^Bearer\s+/i, '');
  const s = token && db.prepare(
    `SELECT u.matricula, u.nome FROM sessoes s JOIN usuarios u USING(matricula) WHERE s.token = ?`,
  ).get(token);
  if (!s) return erro(res, 401, 'Sessão expirada. Entre novamente.');
  req.usuario = s;
  next();
}

function exigirMembro(req, res, next) {
  const f = db.prepare(
    `SELECT f.* FROM frequencias f JOIN membros m ON m.frequencia_id = f.id
     WHERE f.id = ? AND m.matricula = ?`,
  ).get(Number(req.params.id), req.usuario.matricula);
  if (!f) return erro(res, 404, 'Frequência não encontrada.');
  req.frequencia = f;
  next();
}

function membrosDe(id) {
  return db.prepare(
    `SELECT u.matricula, u.nome FROM membros m JOIN usuarios u USING(matricula)
     WHERE m.frequencia_id = ? ORDER BY u.nome`,
  ).all(id);
}

// Opcional: coloque o APK em server/publico/radio-ptt.apk e use
// APK_URL=https://SEU-SERVIDOR.com/download/radio-ptt.apk
app.use('/download', express.static('publico', {
  setHeaders: (res) => res.setHeader('Content-Type', 'application/vnd.android.package-archive'),
}));

app.get('/saude', (_req, res) => res.json({
  ok: true,
  gravacao: gravacaoConfigurada,
  versao: (process.env.RENDER_GIT_COMMIT || 'local').slice(0, 7),
  livekitUrlOk: /^wss?:\/\/[a-z0-9.-]+$/i.test(LIVEKIT_URL),
}));

// ----- cadastro / login -----
// Primeira vez: cria a conta. Depois: entra com a mesma matrícula + PIN.
app.post('/cadastro', (req, res) => {
  if (bloqueado(req.ip)) return erro(res, 429, 'Muitas tentativas. Aguarde 1 minuto.');
  const matricula = String(req.body?.matricula || '').trim().toUpperCase().slice(0, 20);
  const nome = String(req.body?.nome || '').trim().slice(0, 40);
  const pin = String(req.body?.pin || '').trim();

  if (!matricula || !/^\d{4}$/.test(pin)) return erro(res, 400, 'Informe a matrícula e um PIN de 4 números.');

  let u = db.prepare('SELECT * FROM usuarios WHERE matricula = ?').get(matricula);
  if (u) {
    if (!pinConfere(pin, u.pin_hash)) {
      registrarFalha(req.ip);
      return erro(res, 401, 'Essa matrícula já tem cadastro e o PIN não confere.');
    }
    if (nome && nome !== u.nome) {
      db.prepare('UPDATE usuarios SET nome = ? WHERE matricula = ?').run(nome, matricula);
      u.nome = nome;
    }
  } else {
    if (!nome) return erro(res, 400, 'Informe seu nome.');
    db.prepare('INSERT INTO usuarios (matricula, nome, pin_hash) VALUES (?, ?, ?)').run(matricula, nome, hashPin(pin));
    u = { matricula, nome };
  }

  const token = crypto.randomBytes(32).toString('hex');
  db.prepare('INSERT INTO sessoes (token, matricula) VALUES (?, ?)').run(token, matricula);
  res.json({ token, usuario: { matricula: u.matricula, nome: u.nome } });
});

app.post('/sair', autenticar, (req, res) => {
  const token = req.headers.authorization.replace(/^Bearer\s+/i, '');
  db.prepare('DELETE FROM sessoes WHERE token = ?').run(token);
  res.json({ ok: true });
});

app.get('/eu', autenticar, (req, res) => res.json({ usuario: req.usuario, apkUrl: APK_URL }));

// ----- frequências -----
app.get('/frequencias', autenticar, (req, res) => {
  const lista = db.prepare(
    `SELECT f.id, f.nome, f.codigo, f.dono,
       (SELECT COUNT(*) FROM membros WHERE frequencia_id = f.id) AS total
     FROM frequencias f JOIN membros m ON m.frequencia_id = f.id
     WHERE m.matricula = ? ORDER BY f.nome`,
  ).all(req.usuario.matricula);
  res.json({ frequencias: lista, maxPessoas });
});

app.post('/frequencias', autenticar, (req, res) => {
  const nome = String(req.body?.nome || '').trim().slice(0, 40);
  if (!nome) return erro(res, 400, 'Dê um nome para a frequência.');
  let codigo;
  do codigo = novoCodigo();
  while (db.prepare('SELECT 1 FROM frequencias WHERE codigo = ?').get(codigo));

  const { lastInsertRowid } = db.prepare(
    'INSERT INTO frequencias (nome, codigo, dono) VALUES (?, ?, ?)',
  ).run(nome, codigo, req.usuario.matricula);
  db.prepare('INSERT INTO membros (frequencia_id, matricula) VALUES (?, ?)').run(lastInsertRowid, req.usuario.matricula);
  res.json({ id: Number(lastInsertRowid), nome, codigo });
});

// entrar com o código recebido
app.post('/frequencias/entrar', autenticar, (req, res) => {
  const codigo = String(req.body?.codigo || '').trim().toUpperCase();
  const f = db.prepare('SELECT * FROM frequencias WHERE codigo = ?').get(codigo);
  if (!f) return erro(res, 404, 'Código não encontrado.');
  const ja = db.prepare('SELECT 1 FROM membros WHERE frequencia_id = ? AND matricula = ?').get(f.id, req.usuario.matricula);
  if (!ja) {
    if (membrosDe(f.id).length >= maxPessoas) return erro(res, 403, `Frequência cheia (máx. ${maxPessoas}).`);
    db.prepare('INSERT INTO membros (frequencia_id, matricula) VALUES (?, ?)').run(f.id, req.usuario.matricula);
  }
  res.json({ id: f.id, nome: f.nome, codigo: f.codigo });
});

app.get('/frequencias/:id', autenticar, exigirMembro, (req, res) => {
  const f = req.frequencia;
  res.json({
    id: f.id, nome: f.nome, codigo: f.codigo, dono: f.dono,
    membros: membrosDe(f.id), maxPessoas, gravacao: gravacaoConfigurada, apkUrl: APK_URL,
  });
});

// adicionar alguém pela matrícula (qualquer membro pode)
app.post('/frequencias/:id/membros', autenticar, exigirMembro, (req, res) => {
  const matricula = String(req.body?.matricula || '').trim().toUpperCase();
  const u = db.prepare('SELECT matricula, nome FROM usuarios WHERE matricula = ?').get(matricula);
  if (!u) return erro(res, 404, 'Essa matrícula ainda não tem cadastro no app. Envie o convite.');
  const membros = membrosDe(req.frequencia.id);
  if (membros.some((m) => m.matricula === matricula)) return res.json({ membros });
  if (membros.length >= maxPessoas) return erro(res, 403, `Frequência cheia (máx. ${maxPessoas}).`);
  db.prepare('INSERT INTO membros (frequencia_id, matricula) VALUES (?, ?)').run(req.frequencia.id, matricula);
  res.json({ membros: membrosDe(req.frequencia.id) });
});

// remover alguém (o dono remove qualquer um; cada um pode sair)
app.delete('/frequencias/:id/membros/:matricula', autenticar, exigirMembro, (req, res) => {
  const alvo = req.params.matricula.toUpperCase();
  const f = req.frequencia;
  if (alvo !== req.usuario.matricula && f.dono !== req.usuario.matricula) {
    return erro(res, 403, 'Só quem criou a frequência pode remover outras pessoas.');
  }
  if (alvo === f.dono) return erro(res, 400, 'Quem criou a frequência não pode ser removido.');
  db.prepare('DELETE FROM membros WHERE frequencia_id = ? AND matricula = ?').run(f.id, alvo);
  salas.removeParticipant(sala(f.id), alvo).catch(() => {});
  res.json({ membros: membrosDe(f.id) });
});

// token de áudio para entrar na frequência
app.post('/frequencias/:id/token', autenticar, exigirMembro, async (req, res) => {
  try {
    const nomeSala = sala(req.frequencia.id);
    await salas.createRoom({ name: nomeSala, maxParticipants: maxPessoas, emptyTimeout: 600 });
    const at = new AccessToken(LIVEKIT_API_KEY, LIVEKIT_API_SECRET, {
      identity: req.usuario.matricula,   // a matrícula identifica a pessoa
      name: req.usuario.nome,
      ttl: '12h',
    });
    at.addGrant({ roomJoin: true, room: nomeSala, canPublish: true, canSubscribe: true, canPublishData: true });
    res.json({ token: await at.toJwt(), url: LIVEKIT_URL });
  } catch (e) {
    console.error(e);
    erro(res, 500, 'Não foi possível conectar à frequência.');
  }
});

// ----- gravação -----
async function avisarSala(id, dados) {
  await salas.updateRoomMetadata(sala(id), JSON.stringify(dados)).catch(() => {});
}
async function nomesNaSala(id) {
  try {
    return (await salas.listParticipants(sala(id))).map((p) => p.name || p.identity);
  } catch { return []; }
}

app.post('/frequencias/:id/gravacao/iniciar', autenticar, exigirMembro, async (req, res) => {
  if (!gravacaoConfigurada) return erro(res, 501, 'Gravação ainda não configurada no servidor.');
  const f = req.frequencia;
  const aberta = db.prepare('SELECT id FROM gravacoes WHERE frequencia_id = ? AND fim IS NULL').get(f.id);
  if (aberta) return erro(res, 409, 'Já existe uma gravação em andamento.');

  try {
    const arquivo = `gravacoes/freq-${f.id}/${new Date().toISOString().replace(/[:.]/g, '-')}.ogg`;
    const saida = new EncodedFileOutput({
      fileType: EncodedFileType.OGG,
      filepath: arquivo,
      output: { case: 's3', value: new S3Upload(s3Config) },
    });
    const info = await egress.startRoomCompositeEgress(sala(f.id), { file: saida }, { audioOnly: true });
    const participantes = await nomesNaSala(f.id);
    const { lastInsertRowid } = db.prepare(
      `INSERT INTO gravacoes (frequencia_id, egress_id, arquivo, iniciada_por, participantes)
       VALUES (?, ?, ?, ?, ?)`,
    ).run(f.id, info.egressId, arquivo, req.usuario.nome, JSON.stringify(participantes));
    // todos os celulares mostram o aviso "GRAVANDO"
    await avisarSala(f.id, { gravando: true, por: req.usuario.nome });
    res.json({ id: Number(lastInsertRowid) });
  } catch (e) {
    console.error(e);
    erro(res, 500, 'Não foi possível iniciar a gravação. Alguém precisa estar conectado na frequência.');
  }
});

app.post('/frequencias/:id/gravacao/parar', autenticar, exigirMembro, async (req, res) => {
  const f = req.frequencia;
  const g = db.prepare('SELECT * FROM gravacoes WHERE frequencia_id = ? AND fim IS NULL').get(f.id);
  if (!g) return erro(res, 404, 'Nenhuma gravação em andamento.');
  try { await egress.stopEgress(g.egress_id); } catch (e) { console.error(e); }
  const antes = JSON.parse(g.participantes || '[]');
  const agora = await nomesNaSala(f.id);
  const todos = [...new Set([...antes, ...agora])];
  db.prepare(`UPDATE gravacoes SET fim = CURRENT_TIMESTAMP, participantes = ? WHERE id = ?`)
    .run(JSON.stringify(todos), g.id);
  await avisarSala(f.id, { gravando: false });
  res.json({ id: g.id });
});

app.get('/frequencias/:id/gravacoes', autenticar, exigirMembro, (req, res) => {
  const lista = db.prepare(
    `SELECT id, iniciada_por, inicio, fim, participantes, alinhamento IS NOT NULL AS tem_alinhamento
     FROM gravacoes WHERE frequencia_id = ? ORDER BY id DESC LIMIT 50`,
  ).all(req.frequencia.id);
  res.json({ gravacoes: lista.map((g) => ({ ...g, participantes: JSON.parse(g.participantes || '[]') })) });
});

function gravacaoDoUsuario(req, res, next) {
  const g = db.prepare(
    `SELECT g.*, f.nome AS frequencia FROM gravacoes g
     JOIN frequencias f ON f.id = g.frequencia_id
     JOIN membros m ON m.frequencia_id = f.id
     WHERE g.id = ? AND m.matricula = ?`,
  ).get(Number(req.params.gid), req.usuario.matricula);
  if (!g) return erro(res, 404, 'Gravação não encontrada.');
  req.gravacao = g;
  next();
}

// link temporário (1 h) para ouvir a gravação
app.get('/gravacoes/:gid/audio', autenticar, gravacaoDoUsuario, async (req, res) => {
  if (!req.gravacao.fim) return erro(res, 409, 'A gravação ainda está em andamento.');
  res.json({ url: await linkDoAudio(req.gravacao.arquivo) });
});

// gera (ou reaproveita) o alinhamento e devolve o PDF
app.get('/gravacoes/:gid/alinhamento.pdf', autenticar, gravacaoDoUsuario, async (req, res) => {
  const g = req.gravacao;
  if (!g.fim) return erro(res, 409, 'Pare a gravação antes de gerar o alinhamento.');
  const participantes = JSON.parse(g.participantes || '[]');
  try {
    let transcricao = g.transcricao;
    if (!transcricao) {
      transcricao = await transcrever(g.arquivo);
      db.prepare('UPDATE gravacoes SET transcricao = ? WHERE id = ?').run(transcricao, g.id);
    }
    let alinhamento = g.alinhamento && JSON.parse(g.alinhamento);
    if (!alinhamento) {
      alinhamento = await gerarAlinhamento({ transcricao, frequencia: g.frequencia, participantes });
      db.prepare('UPDATE gravacoes SET alinhamento = ? WHERE id = ?').run(JSON.stringify(alinhamento), g.id);
    }
    const pdf = await gerarPdf({ frequencia: g.frequencia, gravacao: g, participantes, alinhamento, transcricao });
    res.setHeader('Content-Type', 'application/pdf');
    res.setHeader('Content-Disposition', `attachment; filename="alinhamento-${g.id}.pdf"`);
    res.send(pdf);
  } catch (e) {
    console.error(e);
    const processando = /NoSuchKey|NotFound/i.test(String(e?.name || e?.message));
    erro(res, processando ? 409 : 500,
      processando ? 'A gravação ainda está sendo salva. Tente em 1 minuto.' : String(e.message || e));
  }
});

// ----- página de convite (abre no celular de quem recebeu o link) -----
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
app.get('/convite/:codigo?', (req, res) => {
  const codigo = esc((req.params.codigo || '').toUpperCase().slice(0, 6));
  res.type('html').send(`<!doctype html><html lang="pt-BR"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${esc(NOME_APP)} – convite</title>
<style>body{font-family:system-ui,sans-serif;background:#111;color:#eee;margin:0;padding:28px;max-width:520px}
h1{color:#ffb300}a.b{display:block;background:#ffb300;color:#111;text-align:center;padding:16px;border-radius:12px;
font-weight:700;text-decoration:none;font-size:18px;margin:20px 0}.c{font-size:34px;letter-spacing:6px;color:#ffb300;font-weight:800}
li{margin:8px 0}</style></head><body>
<h1>${esc(NOME_APP)}</h1>
<p>Você foi convidado para uma frequência da equipe.</p>
${codigo ? `<p>Código da frequência:</p><p class="c">${codigo}</p>` : ''}
${APK_URL ? `<a class="b" href="${esc(APK_URL)}">Baixar o app (Android)</a>` : '<p>Link do app ainda não configurado.</p>'}
<ol><li>Toque em <b>Baixar o app</b> e abra o arquivo baixado.</li>
<li>Se o Android pedir, permita <b>instalar apps desta fonte</b>.</li>
<li>Abra o app, faça o cadastro com sua matrícula e nome.</li>
<li>Toque em <b>Entrar com código</b> e digite o código acima.</li></ol>
<p style="color:#888">iPhone: peça o convite do TestFlight ao gestor.</p>
</body></html>`);
});

app.listen(Number(PORT), () => {
  console.log(`${NOME_APP} – servidor na porta ${PORT}`);
  console.log(`Gravação: ${gravacaoConfigurada ? 'ativada' : 'desativada (configure S3 no .env)'}`);
});
