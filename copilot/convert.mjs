#!/usr/bin/env node
// Converts GitHub Copilot CLI sessions (~/.copilot/session-state/<id>/events.jsonl)
// into funes turns files (https://github.com/huggingface/funes/blob/main/docs/funes-jsonl.md).
//
//   node convert.mjs <events.jsonl | session-dir | session-state-root> <out-dir>
//
// Ids are stable across re-runs: session_id is the session directory name, turn_uuid is the
// event id (the message id for assistant messages), seq is the emission order of an
// append-only log.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

export const HARNESS = 'copilot';

const utc = (s) => {
  const d = new Date(s);
  return Number.isNaN(d.getTime()) ? null : d.toISOString().replace(/\.\d+Z$/, 'Z');
};

const asText = (v) => {
  if (v == null) return '';
  return typeof v === 'string' ? v : JSON.stringify(v);
};

function resultText(data) {
  if (data.success === false) {
    const msg = data.error && data.error.message;
    if (msg) return String(msg);
  }
  const r = data.result;
  if (!r) return '';
  return asText(r.content || r.detailedContent || '');
}

// Returns the turns of one session, or [] when there is nothing to index.
export function convertEvents(sessionId, text) {
  if (!sessionId || sessionId.includes(':')) return [];
  let cwd;
  let ts0 = null;
  let seq = 0;
  const turns = [];
  const seen = new Set();
  const toolNames = new Map();

  const push = (turn) => {
    if (!turn.blocks.length || seen.has(turn.turn_uuid)) return;
    seen.add(turn.turn_uuid);
    const out = { session_id: sessionId, turn_uuid: turn.turn_uuid, seq: seq++, ts: turn.ts,
      role: turn.role, harness: HARNESS };
    if (cwd) out.cwd = cwd;
    if (turn.model) out.model = turn.model;
    out.blocks = turn.blocks;
    turns.push(out);
  };

  for (const line of text.split(/\r?\n/)) {
    if (!line.trim()) continue;
    let ev;
    try { ev = JSON.parse(line); } catch { continue; }
    const d = ev.data || {};
    const ts = utc(ev.timestamp) || ts0;
    if (!ts) continue;
    ts0 = ts0 || ts;

    switch (ev.type) {
      case 'session.start':
        if (d.context && d.context.cwd) cwd = d.context.cwd;
        break;
      case 'user.message': {
        const t = asText(d.content);
        if (t.trim()) push({ turn_uuid: ev.id, ts, role: 'user', blocks: [{ block_type: 'text', text: t }] });
        break;
      }
      case 'assistant.message': {
        const blocks = [];
        if (d.reasoningText && String(d.reasoningText).trim()) {
          blocks.push({ block_type: 'thinking', text: String(d.reasoningText) });
        }
        if (d.content && String(d.content).trim()) {
          blocks.push({ block_type: 'text', text: String(d.content) });
        }
        for (const tr of d.toolRequests || []) {
          toolNames.set(tr.toolCallId, tr.name);
          blocks.push({ block_type: 'tool_use', text: asText(tr.arguments), tool_name: tr.name,
            tool_use_id: tr.toolCallId });
        }
        push({ turn_uuid: d.messageId || ev.id, ts, role: 'assistant', model: d.model || undefined, blocks });
        break;
      }
      case 'tool.execution_start':
        if (d.toolCallId && d.toolName) toolNames.set(d.toolCallId, d.toolName);
        break;
      case 'tool.execution_complete': {
        const block = { block_type: 'tool_result', text: resultText(d) };
        const name = toolNames.get(d.toolCallId);
        if (name) block.tool_name = name;
        if (d.toolCallId) block.tool_use_id = d.toolCallId;
        if (typeof d.success === 'boolean') block.is_error = !d.success;
        push({ turn_uuid: ev.id, ts, role: 'tool', model: d.model || undefined, blocks: [block] });
        break;
      }
      default:
    }
  }
  return turns;
}

function writeAtomic(file, content) {
  const tmp = `${file}.tmp`;
  fs.writeFileSync(tmp, content);
  fs.renameSync(tmp, file);
}

// Converts one session directory; returns the number of turns written.
export function convertSession(sessionDir, outDir) {
  const events = path.join(sessionDir, 'events.jsonl');
  if (!fs.existsSync(events)) return 0;
  const id = path.basename(sessionDir);
  const turns = convertEvents(id, fs.readFileSync(events, 'utf8'));
  if (!turns.length) return 0;
  fs.mkdirSync(outDir, { recursive: true });
  writeAtomic(path.join(outDir, `${id}.funes.jsonl`), turns.map((t) => JSON.stringify(t)).join('\n') + '\n');
  return turns.length;
}

export function sessionDirs(root) {
  if (!fs.existsSync(root)) return [];
  return fs.readdirSync(root, { withFileTypes: true })
    .filter((e) => e.isDirectory() && fs.existsSync(path.join(root, e.name, 'events.jsonl')))
    .map((e) => path.join(root, e.name));
}

function main() {
  const [input, out] = process.argv.slice(2);
  if (!input || !out) {
    console.error('usage: convert.mjs <events.jsonl | session-dir | session-state-root> <out-dir>');
    process.exit(2);
  }
  let dirs;
  if (fs.statSync(input).isFile()) dirs = [path.dirname(input)];
  else if (fs.existsSync(path.join(input, 'events.jsonl'))) dirs = [input];
  else dirs = sessionDirs(input);

  let sessions = 0;
  let turns = 0;
  for (const dir of dirs) {
    try {
      const n = convertSession(dir, out);
      if (n) { sessions++; turns += n; }
    } catch (e) {
      console.error(`skipped ${dir}: ${e.message}`);
    }
  }
  console.log(`converted ${sessions} session(s), ${turns} turn(s)`);
}

if (import.meta.url === pathToFileURL(process.argv[1] || '').href) main();
