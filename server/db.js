// Banco de dados local (SQLite embutido no Node 22.13+).
import { DatabaseSync } from 'node:sqlite';

export const db = new DatabaseSync(process.env.DB_PATH || 'radio.db');

db.exec(`
  PRAGMA journal_mode = WAL;
  PRAGMA foreign_keys = ON;

  CREATE TABLE IF NOT EXISTS usuarios (
    matricula  TEXT PRIMARY KEY,
    nome       TEXT NOT NULL,
    pin_hash   TEXT NOT NULL,
    criado_em  TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
  );

  CREATE TABLE IF NOT EXISTS sessoes (
    token      TEXT PRIMARY KEY,
    matricula  TEXT NOT NULL REFERENCES usuarios(matricula) ON DELETE CASCADE,
    criado_em  TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
  );

  CREATE TABLE IF NOT EXISTS frequencias (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    nome       TEXT NOT NULL,
    codigo     TEXT NOT NULL UNIQUE,
    dono       TEXT NOT NULL REFERENCES usuarios(matricula),
    criado_em  TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
  );

  CREATE TABLE IF NOT EXISTS membros (
    frequencia_id INTEGER NOT NULL REFERENCES frequencias(id) ON DELETE CASCADE,
    matricula     TEXT NOT NULL REFERENCES usuarios(matricula) ON DELETE CASCADE,
    entrou_em     TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (frequencia_id, matricula)
  );

  CREATE TABLE IF NOT EXISTS gravacoes (
    id             INTEGER PRIMARY KEY AUTOINCREMENT,
    frequencia_id  INTEGER NOT NULL REFERENCES frequencias(id) ON DELETE CASCADE,
    egress_id      TEXT,
    arquivo        TEXT NOT NULL,
    iniciada_por   TEXT NOT NULL,
    inicio         TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    fim            TEXT,
    participantes  TEXT,          -- JSON com os nomes
    transcricao    TEXT,
    alinhamento    TEXT           -- JSON gerado pela IA
  );

  -- cada fala da gravação: quem, quando, posição no áudio (segundos) e texto
  CREATE TABLE IF NOT EXISTS trechos (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    gravacao_id  INTEGER NOT NULL REFERENCES gravacoes(id) ON DELETE CASCADE,
    nome         TEXT NOT NULL,
    hora         TEXT NOT NULL,
    ini          REAL NOT NULL,
    fim          REAL NOT NULL,
    texto        TEXT
  );
`);

// se o servidor reiniciou no meio de uma gravação, encerra o que ficou aberto
db.exec('UPDATE gravacoes SET fim = CURRENT_TIMESTAMP WHERE fim IS NULL');
