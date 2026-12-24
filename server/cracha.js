// Crachá: um pacote cifrado que fica no celular. Se o servidor grátis reiniciar e
// perder o banco, o crachá traz de volta o cadastro e as frequências da pessoa.
// Só este servidor consegue criar ou ler um crachá.
import crypto from 'node:crypto';

const base = process.env.SEGREDO_CRACHA || (process.env.LIVEKIT_API_SECRET || '').replace(/\s+/g, '');
const chave = crypto.scryptSync(base, 'radio-ptt-cracha', 32);

export function lacrar(tipo, dados) {
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv('aes-256-gcm', chave, iv);
  c.setAAD(Buffer.from(tipo));
  const corpo = Buffer.concat([c.update(JSON.stringify(dados), 'utf8'), c.final()]);
  return Buffer.concat([iv, c.getAuthTag(), corpo]).toString('base64url');
}

/** Devolve os dados, ou null se o crachá for falso, estragado ou de outro tipo. */
export function abrir(tipo, texto) {
  try {
    const b = Buffer.from(String(texto), 'base64url');
    const d = crypto.createDecipheriv('aes-256-gcm', chave, b.subarray(0, 12), { authTagLength: 16 });
    d.setAAD(Buffer.from(tipo));
    d.setAuthTag(b.subarray(12, 28));
    return JSON.parse(Buffer.concat([d.update(b.subarray(28)), d.final()]).toString('utf8'));
  } catch {
    return null;
  }
}
