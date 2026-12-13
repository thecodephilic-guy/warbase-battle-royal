export const MAX_CHAT_MESSAGE_LENGTH = 140;
export const MAX_CHAT_HISTORY = 24;
export const CHAT_RATE_LIMIT = 4;
export const CHAT_RATE_WINDOW_MS = 4000;

export type ChatChannel = 'ALL' | 'TEAM';

export interface ChatMessageEntry {
  sender: string;
  team: string;
  channel: ChatChannel;
  text: string;
  ts: number;
}

/**
 * Normalizes and bounds incoming player chat text while stripping control and
 * formatting characters so client UI rendering stays single-line and safe.
 */
export function sanitizeChatText(raw: unknown): string | undefined {
  if (typeof raw !== 'string' || raw.length === 0 || raw.length > 512) return undefined;
  const cleaned = raw
    .replace(/[\p{Cc}\p{Cf}]+/gu, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  if (cleaned.length === 0) return undefined;
  return [...cleaned].slice(0, MAX_CHAT_MESSAGE_LENGTH).join('');
}

/** Ensures TEAM chat is only selected when the match mode and player have a valid team. */
export function normalizeChatChannel(raw: unknown, roomMode: string, playerTeam: string): ChatChannel {
  const requested = String(raw ?? '').trim().toUpperCase();
  const hasTeam = (roomMode === 'TDM' || roomMode === 'CONQUEST') && (playerTeam === 'A' || playerTeam === 'B');
  if (requested === 'TEAM' && hasTeam) return 'TEAM';
  return 'ALL';
}

export function pushChatHistory(history: ChatMessageEntry[], entry: ChatMessageEntry, limit = MAX_CHAT_HISTORY): void {
  history.push(entry);
  while (history.length > limit) history.shift();
}

export function visibleChatHistoryForPlayer(history: readonly ChatMessageEntry[], playerTeam: string): ChatMessageEntry[] {
  return history.filter((entry) => entry.channel === 'ALL' || (playerTeam !== '' && playerTeam !== 'NONE' && entry.team === playerTeam));
}
