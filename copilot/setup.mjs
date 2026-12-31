#!/usr/bin/env node
// setup add [MEMORY] | setup remove, for the funes "copilot" integration.
// Environment from funes: FUNES_BIN, FUNES_HOME, FUNES_AGENT_ID.
// Touches only: <COPILOT_HOME>/hooks/funes-<id>.json, the "funes" entry of
// <COPILOT_HOME>/mcp-config.json, and this bundle's own config.json / state.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { convertSession, sessionDirs } from './convert.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const agentId = process.env.FUNES_AGENT_ID || 'copilot';
const funesBin = process.env.FUNES_BIN || 'funes';
const funesHome = process.env.FUNES_HOME || path.join(os.homedir(), '.funes');
const copilotHome = process.env.COPILOT_HOME || path.join(os.homedir(), '.copilot');
const sessionState = path.join(copilotHome, 'session-state');
const spool = path.join(funesHome, 'spool', agentId);
const hooksFile = path.join(copilotHome, 'hooks', `funes-${agentId}.json`);
const mcpFile = path.join(copilotHome, 'mcp-config.json');
const configFile = path.join(here, 'config.json');
const MCP_NAME = 'funes';

// mcp-config.json is JSONC: strip comments and trailing commas outside strings.
export function parseJsonc(text) {
  let out = '';
  let inStr = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (inStr) {
      out += c;
      if (c === '\\') out += text[++i] ?? '';
      else if (c === '"') inStr = false;
    } else if (c === '"') { inStr = true; out += c; }
    else if (c === '/' && text[i + 1] === '/') { while (i < text.length && text[i] !== '\n') i++; out += '\n'; }
    else if (c === '/' && text[i + 1] === '*') { i = text.indexOf('*/', i + 2); i = i < 0 ? text.length : i + 1; }
    else out += c;
  }
  return JSON.parse(out.replace(/,(\s*[}\]])/g, '$1').replace(/^\uFEFF/, ''));
}

const readJson = (file) => (fs.existsSync(file) ? parseJsonc(fs.readFileSync(file, 'utf8')) : {});

function writeJson(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.funes-tmp`;
  fs.writeFileSync(tmp, JSON.stringify(value, null, 2) + '\n');
  fs.renameSync(tmp, file);
}

const q = (s) => `'${s.replace(/'/g, "''")}'`;

function hookEntry(event) {
  const node = process.execPath;
  const hook = path.join(here, 'hook.mjs');
  const posix = (p) => p.replace(/\\/g, '/');
  return {
    type: 'command',
    powershell: `& ${q(node)} ${q(hook)} ${event}`,
    bash: `'${posix(node)}' '${posix(hook)}' ${event}`,
    timeoutSec: 10,
  };
}

function add(memory) {
  fs.mkdirSync(spool, { recursive: true });
  writeJson(configFile, { funesBin, funesHome, spool, sessionState, harnessId: agentId, memory: memory || null });

  const entry = { type: 'local', command: funesBin, args: memory ? ['mcp', memory] : ['mcp'], tools: ['*'] };
  let mcp;
  try {
    mcp = readJson(mcpFile);
  } catch (e) {
    throw new Error(`cannot parse ${mcpFile} (${e.message}); add the "${MCP_NAME}" server by hand: ${JSON.stringify(entry)}`);
  }
  if (fs.existsSync(mcpFile) && !fs.existsSync(`${mcpFile}.pre-funes`)) fs.copyFileSync(mcpFile, `${mcpFile}.pre-funes`);
  mcp.mcpServers = { ...(mcp.mcpServers || {}), [MCP_NAME]: entry };
  writeJson(mcpFile, mcp);

  writeJson(hooksFile, {
    version: 1,
    hooks: {
      sessionStart: [hookEntry('sessionStart')],
      agentStop: [hookEntry('agentStop')],
      sessionEnd: [hookEntry('sessionEnd')],
    },
  });

  let sessions = 0;
  for (const dir of sessionDirs(sessionState)) {
    try { sessions += convertSession(dir, spool) ? 1 : 0; } catch (e) { console.error(`skipped ${dir}: ${e.message}`); }
  }
  console.log(`funes: registered MCP server "${MCP_NAME}" and hooks for Copilot CLI; converted ${sessions} existing session(s)`);

  const check = spawnSync(funesBin, ['--version'], { encoding: 'utf8', windowsHide: true, shell: /\.(cmd|bat)$/i.test(funesBin) });
  if (check.error) console.error(`note: could not run "${funesBin}" (${check.error.message}); set FUNES_BIN or put funes on PATH`);
}

function remove() {
  fs.rmSync(hooksFile, { force: true });
  try {
    const mcp = readJson(mcpFile);
    const entry = mcp.mcpServers && mcp.mcpServers[MCP_NAME];
    if (entry && path.basename(String(entry.command)).replace(/\.exe$/i, '') === path.basename(funesBin).replace(/\.exe$/i, '')) {
      delete mcp.mcpServers[MCP_NAME];
      writeJson(mcpFile, mcp);
    }
  } catch (e) {
    console.error(`note: left ${mcpFile} untouched (${e.message})`);
  }
  console.log('funes: removed Copilot CLI hooks and MCP server');
}

const [action, memory] = process.argv.slice(2);
try {
  if (action === 'add') add(memory);
  else if (action === 'remove') remove();
  else { console.error('usage: setup add [MEMORY] | setup remove'); process.exit(2); }
} catch (e) {
  console.error(`funes copilot setup failed: ${e.message}`);
  process.exit(1);
}
