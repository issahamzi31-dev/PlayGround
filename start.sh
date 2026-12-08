#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT="${PORT:-3000}"
cd "$PROJECT_DIR"

run_timed() {
  printf '+ '
  printf '%q ' "$@"
  printf '\n'
  /usr/bin/time -p "$@"
}

run_timed npm ci --no-audit --no-fund
run_timed mkdir -p "$PROJECT_DIR/dist" /home/runner/work/_temp/omgithub-web
run_timed cp "$PROJECT_DIR/index.html" "$PROJECT_DIR/game.js" "$PROJECT_DIR/dist/"
run_timed node -e 'const fs=require("node:fs");fs.writeFileSync("/home/runner/work/_temp/omgithub-web/deployment-output.json",JSON.stringify({project:"/home/runner/work/PlayGround/PlayGround",directory:"/home/runner/work/PlayGround/PlayGround/dist"}))'

# Run the static build from dist while retaining the app's WebSocket room support.
printf 'Serving built static files from %s on port %s\n' "$PROJECT_DIR/dist" "$PORT"
/usr/bin/time -p node --input-type=module - "$PROJECT_DIR/dist" "$PORT" <<'NODE'
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { WebSocket, WebSocketServer } from 'ws';

const root = path.resolve(process.argv[2]);
const port = Number(process.argv[3]);
const mime = { '.html':'text/html; charset=utf-8', '.js':'text/javascript; charset=utf-8', '.css':'text/css; charset=utf-8', '.json':'application/json' };
const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://localhost');
  let requested;
  try { requested = decodeURIComponent(url.pathname); } catch { res.writeHead(400).end(); return; }
  if (requested === '/') requested = '/index.html';
  const file = path.resolve(root, '.' + requested);
  if (file !== root && !file.startsWith(root + path.sep)) { res.writeHead(404).end(); return; }
  fs.readFile(file, (error, data) => {
    if (error) { res.writeHead(404).end('Not found'); return; }
    res.writeHead(200, { 'Content-Type': mime[path.extname(file)] || 'application/octet-stream', 'Cache-Control':'no-cache' });
    res.end(data);
  });
});
const wss = new WebSocketServer({ server });
const rooms = new Map();
wss.on('connection', ws => {
  ws.id = randomUUID(); ws.room = null;
  ws.send(JSON.stringify({ type:'welcome', id:ws.id }));
  ws.on('message', raw => {
    let msg; try { msg = JSON.parse(raw); } catch { return; }
    if (msg.type === 'join') {
      if (ws.room) rooms.get(ws.room)?.delete(ws);
      ws.room = (msg.room || 'world').replace(/[^a-z0-9_-]/gi, '').slice(0, 24) || 'world';
      if (!rooms.has(ws.room)) rooms.set(ws.room, new Set());
      const room = rooms.get(ws.room); room.add(ws);
      ws.send(JSON.stringify({ type:'joined', room:ws.room, players:[...room].filter(p => p !== ws).map(p => p.id) }));
      broadcast(ws.room, { type:'playerJoin', id:ws.id, name:msg.name }, ws);
    } else if (ws.room) { msg.id = ws.id; broadcast(ws.room, msg, ws); }
  });
  ws.on('close', () => {
    if (!ws.room) return;
    const room = rooms.get(ws.room); room?.delete(ws);
    broadcast(ws.room, { type:'playerLeave', id:ws.id });
    if (!room?.size) rooms.delete(ws.room);
  });
});
function broadcast(room, message, except) {
  for (const client of rooms.get(room) || []) if (client !== except && client.readyState === WebSocket.OPEN) client.send(JSON.stringify(message));
}
server.listen(port, '0.0.0.0', () => console.log(`VoxelCraft static build listening on 0.0.0.0:${port}`));
NODE
