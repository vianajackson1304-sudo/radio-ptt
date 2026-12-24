// Teste completo: duas pessoas falam numa frequência, o servidor grava,
// "transcreve" (IA simulada), resume e gera o PDF.
// Precisa de um LiveKit local: livekit-server --dev
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { RoomServiceClient } from 'livekit-server-sdk';
import { AudioFrame, AudioSource, LocalAudioTrack, Room, TrackPublishOptions, TrackSource } from '@livekit/rtc-node';

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'radio-'));
Object.assign(process.env, {
  LIVEKIT_URL: 'ws://127.0.0.1:7880', LIVEKIT_API_KEY: 'devkey', LIVEKIT_API_SECRET: 'secret',
  DB_PATH: path.join(dir, 'x.db'), PASTA_GRAVACOES: path.join(dir, 'g'), PORT: '3999',
  GROQ_API_KEY: 'teste', GROQ_URL: 'http://127.0.0.1:3998',
});

// IA simulada: acha as falas pelo volume do WAV recebido
let pedidosVoz = 0;
http.createServer(async (req, res) => {
  const partes = []; for await (const p of req) partes.push(p);
  const corpo = Buffer.concat(partes);
  res.setHeader('content-type', 'application/json');
  if (req.url === '/audio/transcriptions') {
    pedidosVoz++;
    const i = corpo.indexOf('RIFF'); const n = corpo.readUInt32LE(i + 40);
    const pcm = corpo.subarray(i + 44, i + 44 + n);
    const segments = []; const words = []; let ini = null; let quieto = 0;
    const passo = 1600;
    for (let a = 0; a * 2 + passo * 2 <= pcm.length; a += passo) {
      let v = 0; for (let k = 0; k < passo; k++) v = Math.max(v, Math.abs(pcm.readInt16LE((a + k) * 2)));
      const t = a / 16000;
      if (v > 500) { ini ??= t; quieto = 0; } else if (ini !== null && ++quieto >= 3) {
        const fim = t - 0.2; const text = ` fala ${segments.length + 1}`;
        segments.push({ start: ini, end: fim, text, no_speech_prob: 0, avg_logprob: 0 });
        words.push({ word: 'fala', start: ini, end: fim }); ini = null; quieto = 0;
      }
    }
    return res.end(JSON.stringify({ segments, words }));
  }
  const conteudo = JSON.parse(corpo).messages[1].content;
  assert.match(conteudo, /Ana: fala/); assert.match(conteudo, /Beto: fala/);
  res.end(JSON.stringify({ choices: [{ message: { content: JSON.stringify({
    resumo: 'Combinação da equipe – manutenção à noite.', decisoes: ['Liberar o caminhão'],
    acoes: [{ acao: 'Trocar o cabo', responsavel: 'Ana', prazo: 'hoje' }], pendencias: [],
  }) } }] }));
}).listen(3998);

await import('./index.js');
const base = 'http://127.0.0.1:3999';
const salas = new RoomServiceClient('http://127.0.0.1:7880', 'devkey', 'secret');
const dormir = (ms) => new Promise((r) => setTimeout(r, ms));
async function api(metodo, rota, token, body) {
  const r = await fetch(base + rota, {
    method: metodo, body: body && JSON.stringify(body),
    headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` },
  });
  const tipo = r.headers.get('content-type') || '';
  return { status: r.status, dados: tipo.includes('json') ? await r.json() : Buffer.from(await r.arrayBuffer()) };
}
async function pessoa(matricula, nome) {
  return (await api('POST', '/cadastro', '', { matricula, nome, pin: '1234' })).dados.token;
}
async function conectar(token, fid) {
  const t = (await api('POST', `/frequencias/${fid}/token`, token, {})).dados;
  const room = new Room(); await room.connect(t.url, t.token, { autoSubscribe: false, dynacast: false });
  const fonte = new AudioSource(16000, 1);
  const faixa = LocalAudioTrack.createAudioTrack('mic', fonte);
  const pub = await room.localParticipant.publishTrack(faixa, new TrackPublishOptions({ source: TrackSource.SOURCE_MICROPHONE }));
  const mudo = (m) => salas.mutePublishedTrack(`freq-${fid}`, room.localParticipant.identity, pub.sid, m);
  await mudo(true);
  return {
    room,
    async falar(seg, hz) {
      await mudo(false); await dormir(150);
      for (let q = 0; q < seg * 50; q++) {
        const d = new Int16Array(320);
        for (let k = 0; k < 320; k++) d[k] = 9000 * Math.sin((2 * Math.PI * hz * (q * 320 + k)) / 16000);
        await fonte.captureFrame(new AudioFrame(d, 16000, 1, 320));
      }
      await fonte.waitForPlayout();
      await mudo(true);
    },
  };
}

const ana = await pessoa('1', 'Ana'); const beto = await pessoa('2', 'Beto'); const intruso = await pessoa('3', 'Outro');
const f = (await api('POST', '/frequencias', ana, { nome: '333' })).dados;
await api('POST', '/frequencias/entrar', beto, { codigo: f.codigo });
const a = await conectar(ana, f.id); const b = await conectar(beto, f.id);

const ini = await api('POST', `/frequencias/${f.id}/gravacao/iniciar`, ana, {});
assert.equal(ini.status, 200, JSON.stringify(ini.dados));
assert.equal((await api('POST', `/frequencias/${f.id}/gravacao/iniciar`, beto, {})).status, 409);
await dormir(1500);
await a.falar(2, 440); await dormir(700);
await b.falar(2, 300); await dormir(200);
await b.falar(1.5, 300); await dormir(700);
await a.falar(1.5, 440); await dormir(700);
const gid = ini.dados.id;
assert.equal((await api('POST', `/frequencias/${f.id}/gravacao/parar`, beto, {})).status, 200);

let g;
for (let i = 0; i < 20; i++) { g = (await api('GET', `/gravacoes/${gid}`, ana)).dados; if (g.status !== 'processando') break; await dormir(500); }
console.log(JSON.stringify(g));
assert.equal(g.status, 'pronta'); assert.equal(g.erro, null);
assert.equal(g.falas[0].nome, 'Ana'); assert.equal(g.falas.at(-1).nome, 'Ana');
assert.ok(g.falas.some((x) => x.nome === 'Beto'));
assert.equal(pedidosVoz, 1);
assert.equal(g.alinhamento.acoes[0].responsavel, 'Ana');
const pdf = await api('GET', `/gravacoes/${gid}/alinhamento.pdf`, beto);
assert.equal(pdf.status, 200); assert.equal(pdf.dados.subarray(0, 5).toString(), '%PDF-');
fs.writeFileSync('teste.pdf', pdf.dados);
assert.equal((await api('GET', `/gravacoes/${gid}`, intruso)).status, 404);
const { url } = (await api('GET', `/gravacoes/${gid}/audio`, ana)).dados;
const wav = Buffer.from(await (await fetch(url)).arrayBuffer());
assert.equal(wav.subarray(0, 4).toString(), 'RIFF'); assert.ok(wav.length > 16000 * 2 * 6, `áudio curto: ${wav.length}`);
console.log('TESTE OK', wav.length);
process.exit(0);
