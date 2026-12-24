// O cadastro e as frequências sobrevivem quando o servidor perde o banco?
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const base = 'http://127.0.0.1:3997';
let proc;
async function ligar() {               // cada partida começa com o banco vazio
  if (proc) { proc.kill(); await new Promise((r) => proc.once('exit', r)); }
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'login-'));
  proc = spawn('node', ['index.js'], { stdio: 'inherit', env: { ...process.env, PORT: '3997',
    LIVEKIT_URL: 'ws://127.0.0.1:7880', LIVEKIT_API_KEY: 'devkey', LIVEKIT_API_SECRET: 'secret',
    DB_PATH: path.join(dir, 'x.db'), PASTA_GRAVACOES: path.join(dir, 'g') } });
  for (let i = 0; i < 50; i++) {
    try { await fetch(`${base}/saude`); return; } catch { await new Promise((r) => setTimeout(r, 200)); }
  }
  throw new Error('servidor não ligou');
}
async function api(metodo, rota, token, body) {
  const r = await fetch(base + rota, { method: metodo, body: body && JSON.stringify(body),
    headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` } });
  return { status: r.status, d: await r.json() };
}
const entrar = async (matricula, nome, pin = '1234') => (await api('POST', '/cadastro', '', { matricula, nome, pin }));
const nomes = (d) => d.membros.map((m) => m.nome).join();

try {
  await ligar();
  const ana = (await entrar('1', 'Ana')).d.token;
  const beto = (await entrar('2', 'Beto')).d.token;
  const caio = (await entrar('3', 'Caio')).d.token;
  const f = (await api('POST', '/frequencias', ana, { nome: '333' })).d;
  for (const t of [beto, caio]) await api('POST', '/frequencias/entrar', t, { codigo: f.codigo });
  const crachaCaio = (await api('GET', '/frequencias', caio)).d.frequencias[0].cracha;   // antes de ser removido
  assert.equal((await api('DELETE', `/frequencias/${f.id}/membros/3`, ana)).status, 200);
  const crachaBeto = (await api('GET', '/frequencias', beto)).d.frequencias[0].cracha;

  await ligar();                       // servidor "dormiu" e perdeu tudo
  assert.equal((await api('GET', '/eu', beto)).d.usuario.nome, 'Beto');
  let r = await api('POST', '/frequencias/restaurar', beto, { crachas: [crachaBeto] });
  assert.equal(r.d.frequencias[0].id, f.id); assert.equal(r.d.frequencias[0].codigo, f.codigo);
  assert.equal(nomes((await api('GET', `/frequencias/${f.id}`, beto)).d), 'Ana,Beto');
  // quem foi removido não volta com um crachá antigo
  r = await api('POST', '/frequencias/restaurar', caio, { crachas: [crachaCaio] });
  assert.equal(r.d.frequencias.length, 0);
  assert.equal(nomes((await api('GET', `/frequencias/${f.id}`, ana)).d), 'Ana,Beto');
  // crachá de outra pessoa ou adulterado não serve
  const outro = (await entrar('9', 'Outro')).d.token;
  assert.equal((await api('POST', '/frequencias/restaurar', outro, { crachas: [crachaBeto, 'xx'] })).d.frequencias.length, 0);
  assert.equal((await api('GET', '/eu', `${beto.slice(0, -3)}AAA`)).status, 401);
  assert.equal((await api('GET', '/eu', crachaBeto)).status, 401);
  // saiu da conta: o crachá deixa de valer
  await api('POST', '/sair', outro, {});
  assert.equal((await api('GET', '/eu', outro)).status, 401);

  await ligar();                       // alguém toma a matrícula da Ana enquanto o banco está vazio
  const falsa = (await entrar('1', 'Falsa', '9999')).d.token;
  assert.equal((await api('GET', '/eu', ana)).d.usuario.nome, 'Ana');
  assert.equal((await api('GET', '/eu', falsa)).status, 401);
  assert.equal((await entrar('1', 'Ana', '1234')).status, 200);
  console.log('LOGIN OK');
} finally { proc?.kill(); }
