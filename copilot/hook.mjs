#!/usr/bin/env node
// Copilot CLI hook for funes. Registered by setup.mjs for sessionStart, agentStop and sessionEnd.
//
//   hook.mjs <event>            reads the event JSON from stdin, starts a detached worker, returns
//   hook.mjs --run <event> [id] the worker: converts changed sessions into the spool, then indexes
//
// The hook itself returns in milliseconds, so it never blocks a turn or trips the hook timeout.
import fs from 'node:fs';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { convertSession, sessionDirs } from './convert.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const configFile = path.join(here, 'config.json');
const stateFile = path.join(here, 'state.json');
const lockFile = path.join(here, 'run.lock');
const logFile = path.join(here, 'hook.log');
const STALE_LOCK_MS = 10 * 60 * 1000;

function log(msg) {
  try {
    if (fs.existsSync(logFile) && fs.statSync(logFile).size > 200 * 1024) fs.rmSync(logFile);
    fs.appendFileSync(logFile, `${new Date().toISOString()} ${msg}\n`);
  } catch { /* logging must never fail a hook */ }
}

function readStdin() {
  return new Promise((resolve) => {
    if (process.stdin.isTTY) return resolve('');
    let data = '';
    const timer = setTimeout(() => resolve(data), 1500);
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (c) => { data += c; });
    process.stdin.on('end', () => { clearTimeout(timer); resolve(data); });
    process.stdin.on('error', () => { clearTimeout(timer); resolve(data); });
  });
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

async function acquireLock(waitMs) {
  const deadline = Date.now() + waitMs;
  for (;;) {
    try {
      fs.closeSync(fs.openSync(lockFile, 'wx'));
      return true;
    } catch {
      try {
        if (Date.now() - fs.statSync(lockFile).mtimeMs > STALE_LOCK_MS) fs.rmSync(lockFile, { force: true });
      } catch { /* the holder just released it */ }
      if (Date.now() >= deadline) return false;
      await sleep(500);
    }
  }
}

function loadState() {
  try { return JSON.parse(fs.readFileSync(stateFile, 'utf8')); } catch { return { sessions: {} }; }
}

async function work(event, currentId) {
  const cfg = JSON.parse(fs.readFileSync(configFile, 'utf8'));
  // A session end waits out a run in progress; a turn just skips, and the next turn catches up.
  if (!(await acquireLock(event === 'sessionEnd' ? 60000 : 0))) return;
  try {
    const state = loadState();
    let converted = 0;
    for (const dir of sessionDirs(cfg.sessionState)) {
      const id = path.basename(dir);
      const mtime = fs.statSync(path.join(dir, 'events.jsonl')).mtimeMs;
      if (id !== currentId && state.sessions[id] === mtime) continue;
      try {
        converted += convertSession(dir, cfg.spool) ? 1 : 0;
        state.sessions[id] = mtime;
      } catch (e) {
        log(`convert ${id}: ${e.message}`);
      }
    }
    fs.writeFileSync(stateFile, JSON.stringify(state));

    const run = spawnSync(cfg.funesBin, ['index', '--harness', cfg.harnessId || 'copilot'], {
      env: { ...process.env, FUNES_HOME: cfg.funesHome },
      timeout: 5 * 60 * 1000,
      windowsHide: true,
      encoding: 'utf8',
      shell: /\.(cmd|bat)$/i.test(cfg.funesBin),
    });
    // 75 (EX_TEMPFAIL): another funes holds the memory; the next run catches up.
    if (run.error) log(`index: ${run.error.message}`);
    else if (run.status !== 0 && run.status !== 75) log(`index exited ${run.status}: ${(run.stderr || '').trim()}`);
    else log(`${event}: ${converted} session(s) converted, index exit ${run.status}`);
  } finally {
    fs.rmSync(lockFile, { force: true });
  }
}

async function main() {
  const args = process.argv.slice(2);
  if (args[0] === '--run') {
    await work(args[1], args[2]);
    return;
  }
  const event = args[0] || 'agentStop';
  let id = '';
  try {
    const payload = JSON.parse((await readStdin()) || '{}');
    id = payload.sessionId || payload.session_id || '';
  } catch { /* an unreadable payload only costs the current-session hint */ }
  if (!fs.existsSync(configFile)) return;
  const child = spawn(process.execPath, [fileURLToPath(import.meta.url), '--run', event, id], {
    detached: true,
    stdio: 'ignore',
    windowsHide: true,
  });
  child.unref();
}

main().catch((e) => { log(e.stack || e.message); }).finally(() => process.exit(0));
