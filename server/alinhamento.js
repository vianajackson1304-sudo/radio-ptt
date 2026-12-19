// Gravações: baixar do armazenamento, transcrever, gerar alinhamento e PDF.
import PDFDocument from 'pdfkit';
import { S3Client, GetObjectCommand } from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';

const {
  S3_ENDPOINT, S3_REGION = 'auto', S3_BUCKET, S3_ACCESS_KEY, S3_SECRET_KEY,
  OPENAI_API_KEY, OPENAI_TRANSCRIBE_MODEL = 'whisper-1',
  ANTHROPIC_API_KEY, ANTHROPIC_MODEL = 'claude-sonnet-5-5',
} = process.env;

export const gravacaoConfigurada = Boolean(S3_BUCKET && S3_ACCESS_KEY && S3_SECRET_KEY);

export const s3Config = {
  accessKey: S3_ACCESS_KEY,
  secret: S3_SECRET_KEY,
  bucket: S3_BUCKET,
  region: S3_REGION,
  endpoint: S3_ENDPOINT,
  forcePathStyle: true,
};

const s3 = gravacaoConfigurada
  ? new S3Client({
      region: S3_REGION,
      endpoint: S3_ENDPOINT,
      forcePathStyle: true,
      credentials: { accessKeyId: S3_ACCESS_KEY, secretAccessKey: S3_SECRET_KEY },
    })
  : null;

export async function linkDoAudio(arquivo) {
  return getSignedUrl(s3, new GetObjectCommand({ Bucket: S3_BUCKET, Key: arquivo }), {
    expiresIn: 60 * 60,
  });
}

async function baixarAudio(arquivo) {
  const r = await s3.send(new GetObjectCommand({ Bucket: S3_BUCKET, Key: arquivo }));
  return Buffer.from(await r.Body.transformToByteArray());
}

export async function transcrever(arquivo) {
  if (!OPENAI_API_KEY) throw new Error('Transcrição não configurada (OPENAI_API_KEY).');
  const audio = await baixarAudio(arquivo);
  const form = new FormData();
  form.append('file', new Blob([audio], { type: 'audio/ogg' }), 'conversa.ogg');
  form.append('model', OPENAI_TRANSCRIBE_MODEL);
  form.append('language', 'pt');
  form.append('response_format', 'text');
  const r = await fetch('https://api.openai.com/v1/audio/transcriptions', {
    method: 'POST',
    headers: { Authorization: `Bearer ${OPENAI_API_KEY}` },
    body: form,
  });
  if (!r.ok) throw new Error(`Falha na transcrição: ${r.status} ${await r.text()}`);
  return (await r.text()).trim();
}

export async function gerarAlinhamento({ transcricao, frequencia, participantes }) {
  if (!ANTHROPIC_API_KEY) throw new Error('Resumo não configurado (ANTHROPIC_API_KEY).');
  const prompt = `Você recebe a transcrição de uma conversa por rádio de uma equipe de campo.
Frequência: ${frequencia}
Participantes: ${participantes.join(', ')}

Escreva um alinhamento objetivo, em português, e responda APENAS com JSON neste formato:
{"resumo": "2 a 4 frases",
 "decisoes": ["..."],
 "acoes": [{"acao": "...", "responsavel": "nome ou 'A definir'", "prazo": "prazo citado ou 'A definir'"}],
 "pendencias": ["..."]}
Não invente nada que não esteja na conversa.

Transcrição:
"""${transcricao}"""`;

  const r = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    headers: {
      'x-api-key': ANTHROPIC_API_KEY,
      'anthropic-version': '2023-06-01',
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      model: ANTHROPIC_MODEL,
      max_tokens: 2000,
      messages: [{ role: 'user', content: prompt }],
    }),
  });
  if (!r.ok) throw new Error(`Falha ao gerar alinhamento: ${r.status} ${await r.text()}`);
  const dados = await r.json();
  const texto = dados.content?.map((c) => c.text || '').join('') || '';
  const json = texto.slice(texto.indexOf('{'), texto.lastIndexOf('}') + 1);
  try {
    return JSON.parse(json);
  } catch {
    return { resumo: texto, decisoes: [], acoes: [], pendencias: [] };
  }
}

export function gerarPdf({ frequencia, gravacao, participantes, alinhamento, transcricao }) {
  return new Promise((resolve, reject) => {
    const doc = new PDFDocument({ size: 'A4', margin: 50 });
    const partes = [];
    doc.on('data', (p) => partes.push(p));
    doc.on('end', () => resolve(Buffer.concat(partes)));
    doc.on('error', reject);

    const titulo = (t) => doc.moveDown(0.8).font('Helvetica-Bold').fontSize(13).text(t).moveDown(0.3);
    const corpo = () => doc.font('Helvetica').fontSize(11);
    const lista = (itens) => {
      corpo();
      if (!itens?.length) return doc.text('Nenhum item.');
      itens.forEach((i) => doc.text(`•  ${i}`, { indent: 10 }));
    };

    doc.font('Helvetica-Bold').fontSize(18).text('Alinhamento da equipe');
    doc.font('Helvetica').fontSize(10).fillColor('#555')
      .text(`Frequência: ${frequencia}`)
      .text(`Início: ${gravacao.inicio} UTC   Fim: ${gravacao.fim || '-'} UTC`)
      .text(`Participantes: ${participantes.join(', ') || '-'}`)
      .fillColor('#000');

    titulo('Resumo');
    corpo().text(alinhamento.resumo || '-');

    titulo('Decisões');
    lista(alinhamento.decisoes);

    titulo('Ações');
    corpo();
    if (!alinhamento.acoes?.length) doc.text('Nenhuma ação.');
    (alinhamento.acoes || []).forEach((a, n) => {
      doc.font('Helvetica-Bold').text(`${n + 1}. ${a.acao}`);
      doc.font('Helvetica').text(`Responsável: ${a.responsavel}   Prazo: ${a.prazo}`, { indent: 14 });
    });

    titulo('Pendências');
    lista(alinhamento.pendencias);

    doc.addPage();
    titulo('Transcrição completa');
    corpo().fontSize(9).text(transcricao || '-');

    doc.end();
  });
}
