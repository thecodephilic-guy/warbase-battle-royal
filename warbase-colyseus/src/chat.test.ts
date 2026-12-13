import assert from 'node:assert/strict';
import { createServer } from 'node:net';
import test from 'node:test';
import { Server } from 'colyseus';
import { WebSocketTransport } from '@colyseus/ws-transport';
import { ColyseusTestServer } from '@colyseus/testing';
import { BattleRoom } from './battle-room.js';
import { roomOperationsMetrics } from './operations-metrics.js';
import {
  CHAT_RATE_LIMIT,
  MAX_CHAT_HISTORY,
  MAX_CHAT_MESSAGE_LENGTH,
  normalizeChatChannel,
  pushChatHistory,
  sanitizeChatText,
  visibleChatHistoryForPlayer,
  type ChatMessageEntry,
} from './chat.js';

async function availablePort(): Promise<number> {
  const socket = createServer();
  await new Promise<void>((resolve, reject) => socket.listen(0, '127.0.0.1', resolve).once('error', reject));
  const address = socket.address();
  if (!address || typeof address === 'string') throw new Error('No loopback port available');
  const port = address.port;
  await new Promise<void>((resolve, reject) => socket.close((error) => error ? reject(error) : resolve()));
  return port;
}

async function waitFor(predicate: () => boolean, timeoutMs = 1500): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate() && Date.now() < deadline) await new Promise((resolve) => setTimeout(resolve, 20));
  assert.ok(predicate(), 'condition did not become true before timeout');
}

test('sanitizeChatText strips control characters, collapses spacing, and enforces bounds', () => {
  assert.equal(sanitizeChatText('  hello\n\tworld\u0007  '), 'hello world');
  assert.equal(sanitizeChatText('   \n\r\t  '), undefined);
  assert.equal(sanitizeChatText(12345), undefined);
  assert.equal(sanitizeChatText('a'.repeat(600)), undefined);
  const clamped = sanitizeChatText('x'.repeat(MAX_CHAT_MESSAGE_LENGTH + 25));
  assert.equal(clamped?.length, MAX_CHAT_MESSAGE_LENGTH);
});

test('normalizeChatChannel enforces team availability and room mode', () => {
  assert.equal(normalizeChatChannel('team', 'CONQUEST', 'A'), 'TEAM');
  assert.equal(normalizeChatChannel('TEAM', 'TDM', 'B'), 'TEAM');
  assert.equal(normalizeChatChannel('TEAM', 'FFA', 'NONE'), 'ALL');
  assert.equal(normalizeChatChannel('TEAM', 'CONQUEST', ''), 'ALL');
  assert.equal(normalizeChatChannel('all', 'CONQUEST', 'A'), 'ALL');
  assert.equal(normalizeChatChannel('invalid', 'CONQUEST', 'A'), 'ALL');
});

test('chat history caps length and filters opposing-team private messages', () => {
  const history: ChatMessageEntry[] = [];
  for (let i = 0; i < MAX_CHAT_HISTORY + 5; i++) {
    pushChatHistory(history, { sender: `p${i}`, team: i % 2 === 0 ? 'A' : 'B', channel: i % 2 === 0 ? 'TEAM' : 'ALL', text: `msg ${i}`, ts: i });
  }
  assert.equal(history.length, MAX_CHAT_HISTORY);
  const teamAView = visibleChatHistoryForPlayer(history, 'A');
  const teamBView = visibleChatHistoryForPlayer(history, 'B');
  assert.ok(teamAView.every((entry) => entry.channel === 'ALL' || entry.team === 'A'));
  assert.ok(teamBView.every((entry) => entry.channel === 'ALL' || entry.team === 'B'));
  assert.ok(teamAView.length > teamBView.length);
});

test('BattleRoom chat validates sender, isolates team channel, replays history, and rate-limits spam', async (t) => {
  const port = await availablePort();
  const server = new Server({ transport: new WebSocketTransport(), greet: false });
  server.define('battle', BattleRoom).filterBy(['room']);
  await server.listen(port, '127.0.0.1');
  const testing = new ColyseusTestServer(server);
  t.after(async () => {
    await testing.cleanup();
    await testing.shutdown();
  });

  const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
  const aliceMsgs: any[] = [];
  const bobMsgs: any[] = [];
  const carolHistory: any[] = [];

  // First client gets Team A; second gets Team B; third gets Team A.
  const alice = await testing.connectTo(room, { username: 'alice', room: 'industrial-public' });
  alice.onMessage('chat', (msg) => aliceMsgs.push(msg));
  alice.onMessage('chat_history', () => {});

  const bob = await testing.connectTo(room, { username: 'bob', room: 'industrial-public' });
  bob.onMessage('chat', (msg) => bobMsgs.push(msg));
  bob.onMessage('chat_history', () => {});

  await waitFor(() => room.state.players.has('alice') && room.state.players.has('bob'));
  assert.equal(room.state.players.get('alice')?.team, 'A');
  assert.equal(room.state.players.get('bob')?.team, 'B');

  // Spoofed sender/team is ignored; ALL reaches both teams cleanly sanitized.
  alice.send('chat', { sender: 'admin', team: 'B', channel: 'ALL', text: '  Push\nObjective   A!  ' });
  await waitFor(() => aliceMsgs.length === 1 && bobMsgs.length === 1);
  assert.deepEqual({ sender: aliceMsgs[0].sender, team: aliceMsgs[0].team, channel: aliceMsgs[0].channel, text: aliceMsgs[0].text }, {
    sender: 'alice',
    team: 'A',
    channel: 'ALL',
    text: 'Push Objective A!',
  });

  // Team A message must reach Alice (Team A) and must NEVER reach Bob (Team B).
  alice.send('chat', { channel: 'TEAM', text: 'Flank left bridge' });
  bob.send('chat', { channel: 'TEAM', text: 'Hold warehouse' });
  await waitFor(() => aliceMsgs.length === 2 && bobMsgs.length === 2);
  assert.equal(aliceMsgs[1].channel, 'TEAM');
  assert.equal(aliceMsgs[1].sender, 'alice');
  assert.equal(bobMsgs[1].channel, 'TEAM');
  assert.equal(bobMsgs[1].sender, 'bob');

  // Carol joins late onto Team A and receives ALL + Team A history, not Bob's Team B secret message.
  const carol = await testing.connectTo(room, { username: 'carol', room: 'industrial-public' });
  carol.onMessage('chat', () => {});
  carol.onMessage('chat_history', (payload) => carolHistory.push(...(payload?.messages ?? [])));
  carol.send('chat_sync');
  await waitFor(() => carolHistory.length >= 2);
  assert.equal(carolHistory.length, 2);
  assert.ok(carolHistory.some((m) => m.sender === 'alice' && m.channel === 'ALL'));
  assert.ok(carolHistory.some((m) => m.sender === 'alice' && m.channel === 'TEAM' && m.text === 'Flank left bridge'));
  assert.ok(!carolHistory.some((m) => m.sender === 'bob' && m.channel === 'TEAM'));

  // Rate limit: Alice already sent 2 messages; remaining allowed up to CHAT_RATE_LIMIT, extra gets dropped.
  const limitedBefore = roomOperationsMetrics.get(room.roomId)!.rateLimitedMessages;
  for (let i = 0; i < CHAT_RATE_LIMIT + 3; i++) {
    alice.send('chat', { channel: 'ALL', text: `burst ${i}` });
  }
  await waitFor(() => roomOperationsMetrics.get(room.roomId)!.rateLimitedMessages > limitedBefore);
  assert.ok(aliceMsgs.length <= CHAT_RATE_LIMIT + 1);

  await carol.leave();
  await bob.leave();
  await alice.leave();
});
