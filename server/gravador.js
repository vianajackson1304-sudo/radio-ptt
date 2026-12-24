// Gravador: entra na frequência como participante invisível, escuta cada
// transmissão e guarda o áudio + quem falou. Não depende de armazenamento externo.
import fs from 'node:fs';
import path from 'node:path';
import { AudioStream, Room, RoomEvent, TrackKind } from '@livekit/rtc-node';
import { db } from './db.js';

export const TAXA = 16000;                 // amostras por segundo (mono, 16 bits)
const PASTA = process.env.PASTA_GRAVACOES || 'gravacoes';
const SILENCIO_MS = 1200;                  // pausa que encerra uma fala
const MAX_FALA_S = 30;                     // falas longas são divididas
const MIN_FALA_S = 0.3;
const VOLUME_MINIMO = 90;                  // abaixo disso é considerado silêncio
const DURACAO_MAX_MS = 2 * 60 * 60 * 1000; // segurança: encerra depois de 2 h
const SALA_VAZIA_MS = 60_000;

fs.mkdirSync(PASTA, { recursive: true });
export const caminhoPcm = (gid) => path.join(PASTA, `${gid}.pcm`);

function volume(amostras) {
  let soma = 0;
  for (const a of amostras) soma += a * a;
  return Math.sqrt(soma / (amostras.length || 1));
}

export class Gravador {
  constructor(gid, aoEncerrar) {
    this.gid = gid;
    this.aoEncerrar = aoEncerrar;     // chamado se a gravação terminar sozinha
    this.sala = new Room();
    this.falas = new Map();           // sid da faixa -> fala em andamento
    this.mudas = new Set();
    this.esperas = new Map();
    this.posicao = 0;                 // amostras já gravadas
    this.fd = fs.openSync(caminhoPcm(gid), 'w');
    this.inserir = db.prepare(
      `INSERT INTO trechos (gravacao_id, nome, hora, ini, fim) VALUES (?, ?, ?, ?, ?)`,
    );
  }

  async conectar(url, token) {
    this.sala
      .on(RoomEvent.TrackSubscribed, (faixa, pub, pessoa) => {
        if (faixa.kind !== TrackKind.KIND_AUDIO) return;
        if (pub.muted) this.mudas.add(pub.sid);
        this.#escutar(faixa, pub.sid, pessoa).catch((e) => console.error('Gravador:', e));
      })
      .on(RoomEvent.TrackMuted, (pub) => {
        // espera o finalzinho do áudio que ainda está a caminho
        clearTimeout(this.esperas.get(pub.sid));
        this.esperas.set(pub.sid, setTimeout(() => {
          this.mudas.add(pub.sid);
          this.#fechar(pub.sid);
        }, 400));
      })
      .on(RoomEvent.TrackUnmuted, (pub) => {
        clearTimeout(this.esperas.get(pub.sid));   // apertou o PTT de novo antes do corte
        this.mudas.delete(pub.sid);
      })
      .on(RoomEvent.TrackUnsubscribed, (_f, pub) => this.#fechar(pub.sid))
      .on(RoomEvent.Disconnected, () => this.#terminarSozinho());
    await this.sala.connect(url, token, { autoSubscribe: true, dynacast: false });

    let vaziaDesde = 0;
    const inicio = Date.now();
    this.vigia = setInterval(() => {
      if (this.sala.remoteParticipants.size) vaziaDesde = 0;
      else vaziaDesde ||= Date.now();
      const vazia = vaziaDesde && Date.now() - vaziaDesde > SALA_VAZIA_MS;
      if (vazia || Date.now() - inicio > DURACAO_MAX_MS) this.#terminarSozinho();
    }, 5000);
  }

  async #escutar(faixa, sid, pessoa) {
    for await (const quadro of new AudioStream(faixa, TAXA, 1)) {
      if (this.parado) break;
      if (this.mudas.has(sid)) continue;
      const dados = Int16Array.from(quadro.data);
      const temVoz = volume(dados) >= VOLUME_MINIMO;
      let f = this.falas.get(sid);
      if (!f) {
        if (!temVoz) continue;
        f = { nome: pessoa.name || pessoa.identity, hora: new Date().toISOString(), partes: [], n: 0, quieto: 0 };
        this.falas.set(sid, f);
      }
      f.partes.push(dados);
      f.n += dados.length;
      f.quieto = temVoz ? 0 : f.quieto + dados.length;
      if (f.quieto > (SILENCIO_MS / 1000) * TAXA || f.n > MAX_FALA_S * TAXA) this.#fechar(sid);
    }
    this.#fechar(sid);
  }

  #fechar(sid) {
    const f = this.falas.get(sid);
    this.falas.delete(sid);
    if (!f || this.fd === null || f.n - f.quieto < MIN_FALA_S * TAXA) return;
    const ini = this.posicao / TAXA;
    for (const p of f.partes) fs.writeSync(this.fd, Buffer.from(p.buffer, p.byteOffset, p.byteLength));
    this.posicao += f.n;
    const fim = this.posicao / TAXA;
    const pausa = Buffer.alloc(TAXA);  // 0,5 s de silêncio entre as falas
    fs.writeSync(this.fd, pausa);
    this.posicao += pausa.length / 2;
    this.inserir.run(this.gid, f.nome, f.hora, ini, fim);
  }

  #terminarSozinho() {
    if (this.parado) return;
    this.aoEncerrar?.();
  }

  async parar() {
    if (this.parado) return;
    await new Promise((r) => setTimeout(r, 500));
    this.parado = true;
    clearInterval(this.vigia);
    for (const sid of [...this.falas.keys()]) this.#fechar(sid);
    fs.closeSync(this.fd);
    this.fd = null;
    await this.sala.disconnect().catch(() => {});
  }
}

/** Transforma o áudio bruto em WAV (o trecho pedido, em segundos). */
export function lerWav(gid, ini = 0, fim = Infinity) {
  const arq = caminhoPcm(gid);
  const total = fs.statSync(arq).size;
  const de = Math.min(total, Math.round(ini * TAXA) * 2);
  const ate = Math.min(total, fim === Infinity ? total : Math.round(fim * TAXA) * 2);
  const n = Math.max(0, ate - de);
  const wav = Buffer.alloc(44 + n);
  wav.write('RIFF', 0); wav.writeUInt32LE(36 + n, 4); wav.write('WAVEfmt ', 8);
  wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(TAXA, 24); wav.writeUInt32LE(TAXA * 2, 28);
  wav.writeUInt16LE(2, 32); wav.writeUInt16LE(16, 34);
  wav.write('data', 36); wav.writeUInt32LE(n, 40);
  const fd = fs.openSync(arq, 'r');
  try { fs.readSync(fd, wav, 44, n, de); } finally { fs.closeSync(fd); }
  return wav;
}
