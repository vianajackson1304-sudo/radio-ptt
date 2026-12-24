// Servidor do app Rádio PTT
// Cadastro (matrícula + nome + PIN), frequências de até 10 pessoas,
// tokens de áudio e vídeo (LiveKit), gravação com IA, alinhamento em PDF e página de convite.

import 'dotenv/config';
import crypto from 'node:crypto';
import express from 'express';
import fs from 'node:fs';
import { AccessToken, RoomServiceClient } from 'livekit-server-sdk';
import { db } from './db.js';
import { iaConfigurada, transcrever, resumir, gerarPdf } from './alinhamento.js';
import { abrir, lacrar } from './cracha.js';
import { Gravador, caminhoPcm, lerWav } from './gravador.js';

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
app.use(express.json({ limit: '200kb' }));

function autenticar(req, res, next) {
  const c = abrir('pessoa', (req.headers.authorization || '').replace(/^Bearer\s+/i, ''));
  const negar = () => erro(res, 401, 'Sessão expirada. Entre novamente.');
  if (!c || db.prepare('SELECT 1 FROM revogados WHERE id = ?').get(c.id)) return negar();
  let u = db.prepare('SELECT * FROM usuarios WHERE matricula = ?').get(c.matricula);
  // Banco vazio depois de reiniciar: recria pelo crachá. Se outra pessoa se cadastrou
  // com a mesma matrícula nesse meio-tempo, vale o cadastro mais antigo.
  if (!u || (u.pin_hash !== c.pin_hash && c.criado_em < u.criado_em)) {
    db.prepare(`INSERT INTO usuarios (matricula, nome, pin_hash, criado_em) VALUES (?, ?, ?, ?)
      ON CONFLICT(matricula) DO UPDATE SET nome = excluded.nome, pin_hash = excluded.pin_hash, criado_em = excluded.criado_em`)
      .run(c.matricula, c.nome, c.pin_hash, c.criado_em);
    u = c;
  }
  if (u.pin_hash !== c.pin_hash) return negar();
  req.cracha = c;
  req.usuario = { matricula: u.matricula, nome: u.nome };
  next();
}

function exigirMembro(req, res, next) {
  const f = db.prepare(
    `SELECT f.* FROM frequencias f JOIN membros m ON m.frequencia_id = f.id
     WHERE f.id = ? AND m.matricula = ? AND m.ativo = 1`,
  ).get(Number(req.params.id), req.usuario.matricula);
  if (!f) return erro(res, 404, 'Frequência não encontrada.');
  req.frequencia = f;
  next();
}

function membrosDe(id) {
  return db.prepare(
    `SELECT m.matricula, COALESCE(u.nome, m.nome) AS nome FROM membros m LEFT JOIN usuarios u USING(matricula)
     WHERE m.frequencia_id = ? AND m.ativo = 1 ORDER BY 2`,
  ).all(id);
}

const mudarMembro = db.prepare(
  `INSERT INTO membros (frequencia_id, matricula, nome, ativo, mudou_em) VALUES (?, ?, ?, ?, ?)
   ON CONFLICT(frequencia_id, matricula) DO UPDATE
     SET nome = excluded.nome, ativo = excluded.ativo, mudou_em = excluded.mudou_em
     WHERE excluded.mudou_em > membros.mudou_em`);
const definirMembro = (fid, u, ativo) => {
  const antes = db.prepare('SELECT mudou_em FROM membros WHERE frequencia_id = ? AND matricula = ?').get(fid, u.matricula);
  mudarMembro.run(fid, u.matricula, u.nome, ativo ? 1 : 0, Math.max(Date.now(), (antes?.mudou_em || 0) + 1));
};

/** Crachá da frequência: nome, código e quem faz parte. */
function crachaDaFrequencia(f) {
  const membros = db.prepare(
    `SELECT m.matricula, COALESCE(u.nome, m.nome) AS nome, m.ativo, m.mudou_em
     FROM membros m LEFT JOIN usuarios u USING(matricula) WHERE m.frequencia_id = ?`,
  ).all(f.id);
  return lacrar('frequencia', { id: f.id, nome: f.nome, codigo: f.codigo, dono: f.dono, membros });
}

function restaurarFrequencia(c) {
  const mesma = db.prepare('SELECT id, codigo FROM frequencias WHERE id = ? OR codigo = ?').all(c.id, c.codigo);
  if (!mesma.length) {
    db.prepare('INSERT INTO frequencias (id, nome, codigo, dono) VALUES (?, ?, ?, ?)').run(c.id, c.nome, c.codigo, c.dono);
  } else if (mesma.length > 1 || mesma[0].id !== c.id || mesma[0].codigo !== c.codigo) {
    return;
  }
  for (const m of c.membros) mudarMembro.run(c.id, m.matricula, m.nome, m.ativo, m.mudou_em);
}

// Opcional: coloque o APK em server/publico/radio-ptt.apk e use
// APK_URL=https://SEU-SERVIDOR.com/download/radio-ptt.apk
app.use('/download', express.static('publico', {
  setHeaders: (res) => res.setHeader('Content-Type', 'application/vnd.android.package-archive'),
}));

app.get('/saude', (_req, res) => res.json({
  ok: true,
  gravacao: true,
  ia: iaConfigurada,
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
    u = { matricula, nome, pin_hash: hashPin(pin), criado_em: Date.now() };
    db.prepare('INSERT INTO usuarios (matricula, nome, pin_hash, criado_em) VALUES (?, ?, ?, ?)')
      .run(u.matricula, u.nome, u.pin_hash, u.criado_em);
  }

  const token = lacrar('pessoa', {
    id: crypto.randomBytes(12).toString('hex'),
    matricula: u.matricula, nome: u.nome, pin_hash: u.pin_hash, criado_em: u.criado_em,
  });
  res.json({ token, usuario: { matricula: u.matricula, nome: u.nome } });
});

app.post('/sair', autenticar, (req, res) => {
  db.prepare('INSERT OR IGNORE INTO revogados (id) VALUES (?)').run(req.cracha.id);
  res.json({ ok: true });
});

app.get('/eu', autenticar, (req, res) => res.json({ usuario: req.usuario, apkUrl: APK_URL }));

// ----- frequências -----
function listar(req, res) {
  const lista = db.prepare(
    `SELECT f.id, f.nome, f.codigo, f.dono,
       (SELECT COUNT(*) FROM membros WHERE frequencia_id = f.id AND ativo = 1) AS total
     FROM frequencias f JOIN membros m ON m.frequencia_id = f.id
     WHERE m.matricula = ? AND m.ativo = 1 ORDER BY f.nome`,
  ).all(req.usuario.matricula);
  res.json({ frequencias: lista.map((f) => ({ ...f, cracha: crachaDaFrequencia(f) })), maxPessoas });
}
app.get('/frequencias', autenticar, listar);

// O app manda os crachás guardados e recebe a lista atualizada.
app.post('/frequencias/restaurar', autenticar, (req, res) => {
  const crachas = Array.isArray(req.body?.crachas) ? req.body.crachas.slice(0, 50) : [];
  for (const texto of crachas) {
    const c = abrir('frequencia', texto);
    if (c?.membros?.some((m) => m.matricula === req.usuario.matricula)) restaurarFrequencia(c);
  }
  listar(req, res);
});

app.post('/frequencias', autenticar, (req, res) => {
  const nome = String(req.body?.nome || '').trim().slice(0, 40);
  if (!nome) return erro(res, 400, 'Dê um nome para a frequência.');
  let codigo;
  do codigo = novoCodigo();
  while (db.prepare('SELECT 1 FROM frequencias WHERE codigo = ?').get(codigo));

  // número sorteado: não se repete mesmo que o banco comece do zero
  const id = crypto.randomInt(1, 2 ** 47);
  db.prepare('INSERT INTO frequencias (id, nome, codigo, dono) VALUES (?, ?, ?, ?)').run(id, nome, codigo, req.usuario.matricula);
  definirMembro(id, req.usuario, true);
  res.json({ id, nome, codigo });
});

// entrar com o código recebido
app.post('/frequencias/entrar', autenticar, (req, res) => {
  const codigo = String(req.body?.codigo || '').trim().toUpperCase();
  const f = db.prepare('SELECT * FROM frequencias WHERE codigo = ?').get(codigo);
  if (!f) return erro(res, 404, 'Código não encontrado. Confira o código ou peça para alguém da equipe abrir a frequência e tente de novo.');
  const ja = db.prepare('SELECT 1 FROM membros WHERE frequencia_id = ? AND matricula = ? AND ativo = 1').get(f.id, req.usuario.matricula);
  if (!ja) {
    if (membrosDe(f.id).length >= maxPessoas) return erro(res, 403, `Frequência cheia (máx. ${maxPessoas}).`);
    definirMembro(f.id, req.usuario, true);
  }
  res.json({ id: f.id, nome: f.nome, codigo: f.codigo });
});

app.get('/frequencias/:id', autenticar, exigirMembro, (req, res) => {
  const f = req.frequencia;
  res.json({
    id: f.id, nome: f.nome, codigo: f.codigo, dono: f.dono,
    membros: membrosDe(f.id), maxPessoas, gravacao: true, ia: iaConfigurada, apkUrl: APK_URL,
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
  definirMembro(req.frequencia.id, u, true);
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
  const m = membrosDe(f.id).find((x) => x.matricula === alvo);
  if (m) definirMembro(f.id, m, false);
  salas.removeParticipant(sala(f.id), alvo).catch(() => {});
  res.json({ membros: membrosDe(f.id) });
});

// token de áudio para entrar na frequência
app.post('/frequencias/:id/token', autenticar, exigirMembro, async (req, res) => {
  try {
    const nomeSala = sala(req.frequencia.id);
    await salas.createRoom({ name: nomeSala, maxParticipants: maxPessoas + 1 /* gravador */, emptyTimeout: 600 });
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

const gravadores = new Map();   // frequência -> { gid, gravador }
const processos = new Map();    // gravação -> IA em andamento
const errosIa = new Map();      // gravação -> última mensagem de erro

app.post('/frequencias/:id/gravacao/iniciar', autenticar, exigirMembro, async (req, res) => {
  const f = req.frequencia;
  if (gravadores.has(f.id)) return erro(res, 409, 'Já existe uma gravação em andamento.');
  gravadores.set(f.id, null);   // reserva, para dois toques juntos não gravarem em dobro
  let gid;
  try {
    gid = Number(db.prepare(
      `INSERT INTO gravacoes (frequencia_id, arquivo, iniciada_por, participantes) VALUES (?, '', ?, ?)`,
    ).run(f.id, req.usuario.nome, JSON.stringify([req.usuario.nome])).lastInsertRowid);
    const at = new AccessToken(LIVEKIT_API_KEY, LIVEKIT_API_SECRET, {
      identity: `gravador-${gid}`, name: 'Gravador', ttl: '3h',
    });
    at.addGrant({
      roomJoin: true, room: sala(f.id), hidden: true,
      canPublish: false, canPublishData: false, canSubscribe: true,
    });
    const gravador = new Gravador(gid, () => encerrarGravacao(f.id).catch(console.error));
    gravadores.set(f.id, { gid, gravador });
    await gravador.conectar(LIVEKIT_URL, await at.toJwt());
    // todos os celulares mostram o aviso "GRAVANDO"
    await avisarSala(f.id, { gravando: true, por: req.usuario.nome });
    res.json({ id: gid });
  } catch (e) {
    console.error(e);
    await gravadores.get(f.id)?.gravador.parar().catch(() => {});
    gravadores.delete(f.id);
    if (gid) db.prepare('DELETE FROM gravacoes WHERE id = ?').run(gid);
    erro(res, 500, 'Não foi possível iniciar a gravação. Tente de novo.');
  }
});

async function encerrarGravacao(fid) {
  const g = gravadores.get(fid);
  if (!g || g.parando) return g?.gid;
  g.parando = true;
  await g.gravador.parar();
  const nomes = db.prepare('SELECT DISTINCT nome FROM trechos WHERE gravacao_id = ?').all(g.gid).map((t) => t.nome);
  const antes = JSON.parse(db.prepare('SELECT participantes FROM gravacoes WHERE id = ?').get(g.gid)?.participantes || '[]');
  db.prepare('UPDATE gravacoes SET fim = CURRENT_TIMESTAMP, participantes = ? WHERE id = ?')
    .run(JSON.stringify([...new Set([...antes, ...nomes])]), g.gid);
  gravadores.delete(fid);
  await avisarSala(fid, { gravando: false });
  processar(g.gid);   // já vai transformando em texto
  return g.gid;
}

app.post('/frequencias/:id/gravacao/parar', autenticar, exigirMembro, async (req, res) => {
  if (!gravadores.get(req.frequencia.id)) {
    await avisarSala(req.frequencia.id, { gravando: false });
    return erro(res, 404, 'Nenhuma gravação em andamento.');
  }
  res.json({ id: await encerrarGravacao(req.frequencia.id) });
});

const falasDe = (gid) => db.prepare(
  "SELECT nome, hora, texto FROM trechos WHERE gravacao_id = ? AND texto <> '' ORDER BY hora, id",
).all(gid);
const faltaTexto = (gid) => Boolean(
  db.prepare('SELECT 1 FROM trechos WHERE gravacao_id = ? AND texto IS NULL LIMIT 1').get(gid));

// Áudio -> texto -> resumo. Continua de onde parou se algo falhar.
function processar(gid) {
  if (processos.has(gid)) return processos.get(gid);
  const p = (async () => {
    errosIa.delete(gid);
    if (!iaConfigurada) throw new Error('Falta ligar a IA no servidor (chave GROQ_API_KEY).');
    if (faltaTexto(gid)) {
      if (!fs.existsSync(caminhoPcm(gid))) throw new Error('O áudio desta gravação não está mais no servidor.');
      await transcrever(gid);
    }
    const g = db.prepare(
      'SELECT g.*, f.nome AS frequencia FROM gravacoes g JOIN frequencias f ON f.id = g.frequencia_id WHERE g.id = ?',
    ).get(gid);
    const falas = falasDe(gid);
    if (g && !g.alinhamento && falas.length) {
      const a = await resumir({ falas, frequencia: g.frequencia, participantes: JSON.parse(g.participantes || '[]') });
      db.prepare('UPDATE gravacoes SET alinhamento = ? WHERE id = ?').run(JSON.stringify(a), gid);
    }
  })()
    .catch((e) => { console.error(e); errosIa.set(gid, String(e.message || e)); })
    .finally(() => processos.delete(gid));
  processos.set(gid, p);
  return p;
}
const pendente = (g) => faltaTexto(g.id) || (!g.alinhamento && falasDe(g.id).length > 0);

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
     WHERE g.id = ? AND m.matricula = ? AND m.ativo = 1`,
  ).get(Number(req.params.gid), req.usuario.matricula);
  if (!g) return erro(res, 404, 'Gravação não encontrada.');
  req.gravacao = g;
  next();
}

// texto da conversa (o app consulta até ficar pronto)
app.get('/gravacoes/:gid', autenticar, gravacaoDoUsuario, (req, res) => {
  const g = req.gravacao;
  if (g.fim && pendente(g) && !processos.has(g.id) && (req.query.tentar || !errosIa.has(g.id))) processar(g.id);
  res.json({
    id: g.id, frequencia: g.frequencia, inicio: g.inicio, fim: g.fim, iniciada_por: g.iniciada_por,
    participantes: JSON.parse(g.participantes || '[]'),
    status: !g.fim ? 'gravando' : processos.has(g.id) ? 'processando' : errosIa.has(g.id) ? 'erro' : 'pronta',
    erro: errosIa.get(g.id) || null,
    falas: falasDe(g.id),
    alinhamento: g.alinhamento ? JSON.parse(g.alinhamento) : null,
  });
});

// link temporário (1 h) para ouvir a gravação
const links = new Map();
app.get('/gravacoes/:gid/audio', autenticar, gravacaoDoUsuario, (req, res) => {
  const { id, fim } = req.gravacao;
  if (!fim) return erro(res, 409, 'A gravação ainda está em andamento.');
  if (!fs.existsSync(caminhoPcm(id))) return erro(res, 404, 'O áudio não está mais no servidor. O texto continua disponível.');
  const agora = Date.now();
  for (const [k, v] of links) if (v.ate < agora) links.delete(k);
  const chave = crypto.randomBytes(24).toString('hex');
  links.set(chave, { id, ate: agora + 3_600_000 });
  res.json({ url: `${req.protocol}://${req.get('host')}/ouvir/${chave}.wav` });
});
app.get('/ouvir/:chave.wav', (req, res) => {
  const l = links.get(req.params.chave);
  if (!l || l.ate < Date.now() || !fs.existsSync(caminhoPcm(l.id))) return erro(res, 404, 'Link vencido.');
  res.type('audio/wav').send(lerWav(l.id));
});

app.get('/gravacoes/:gid/alinhamento.pdf', autenticar, gravacaoDoUsuario, async (req, res) => {
  const { id, fim } = req.gravacao;
  if (!fim) return erro(res, 409, 'Pare a gravação antes de gerar o alinhamento.');
  try {
    if (pendente(req.gravacao)) await processar(id);
    const g = db.prepare('SELECT * FROM gravacoes WHERE id = ?').get(id);
    const falas = falasDe(id);
    if (!falas.length) return erro(res, 422, errosIa.get(id) || 'Nenhuma fala foi reconhecida nesta gravação.');
    const pdf = await gerarPdf({
      frequencia: req.gravacao.frequencia, gravacao: g, falas,
      participantes: JSON.parse(g.participantes || '[]'),
      alinhamento: g.alinhamento ? JSON.parse(g.alinhamento) : null,
      avisoIa: errosIa.get(id),
    });
    res.setHeader('Content-Type', 'application/pdf');
    res.setHeader('Content-Disposition', `attachment; filename="alinhamento-${id}.pdf"`);
    res.send(pdf);
  } catch (e) {
    console.error(e);
    erro(res, 500, 'Não foi possível gerar o PDF.');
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
  console.log(`IA (texto e resumo): ${iaConfigurada ? 'ativada' : 'desativada (falta GROQ_API_KEY)'}`);
});
