import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { WebSocketServer, WebSocket } from 'ws';

const root = process.cwd();
const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://localhost');
  let file = url.pathname === '/' ? '/index.html' : url.pathname;
  file = path.normalize(file).replace(/^([.][.][/\\])+/, '');
  const full = path.join(root, file);
  if (!full.startsWith(root)) { res.writeHead(403); res.end(); return; }
  fs.readFile(full, (err, data) => {
    if (err) { res.writeHead(404); res.end('Not found'); return; }
    const ext = path.extname(full);
    const types = { '.html':'text/html; charset=utf-8', '.js':'text/javascript', '.css':'text/css', '.json':'application/json', '.glb':'model/gltf-binary' };
    res.writeHead(200, {'Content-Type':types[ext] || 'application/octet-stream'});
    res.end(data);
  });
});
const wss = new WebSocketServer({ server });
const rooms = new Map();

wss.on('connection', (ws) => {
  ws.room = null; ws.id = crypto.randomUUID();
  ws.send(JSON.stringify({type:'welcome', id:ws.id}));
  ws.on('message', (raw) => {
    let msg; try { msg = JSON.parse(raw); } catch { return; }
    if (msg.type === 'join') {
      if (ws.room) rooms.get(ws.room)?.delete(ws);
      ws.room = (msg.room || 'world').replace(/[^a-z0-9_-]/gi,'').slice(0,24) || 'world';
      if (!rooms.has(ws.room)) rooms.set(ws.room, new Set());
      const room = rooms.get(ws.room); room.add(ws);
      ws.send(JSON.stringify({type:'joined', room:ws.room, players:[...room].filter(p=>p!==ws).map(p=>p.id)}));
      broadcast(ws.room, {type:'playerJoin', id:ws.id}, ws);
    } else if (ws.room) {
      msg.id = ws.id;
      broadcast(ws.room, msg, null);
    }
  });
  ws.on('close', () => {
    if (ws.room) { const room=rooms.get(ws.room); room?.delete(ws); broadcast(ws.room,{type:'playerLeave',id:ws.id},null); if(!room?.size) rooms.delete(ws.room); }
  });
});
function broadcast(room, msg, except) {
  for (const ws of rooms.get(room)||[]) if (ws.readyState===WebSocket.OPEN && ws!==except) ws.send(JSON.stringify(msg));
}
server.listen(3002, '0.0.0.0', () => console.log('VoxelCraft on http://localhost:3002'));
