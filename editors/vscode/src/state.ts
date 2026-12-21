// Shared mutable state for the pairup session attached to this window.
export interface PlanItem { id: string; title: string; files: string[]; status: string }
/** Review mode (`show` with a base ref): what changed since then, worked out by `pairup mcp` (see bin/pairup). */
export interface Review {
  base: string;
  status: 'added' | 'deleted' | 'modified' | 'unchanged';
  old: string;
  hunks: number[][] | null; // [i1, i2, j1, j2]: old lines i1..i2 became new lines j1..j2 (0-based, half-open)
  added: number;
  removed: number;
}
export interface Stop { path: string; s: number; e: number; title?: string; text: string; node?: string; review?: Review }
export interface Update { at: number; text: string }
export interface ChatMsg { who: 'you' | 'agent' | 'system'; text: string; html?: string }
export interface Selection { rel: string; s: number; e: number; text: string; lang: string }
export interface LogLine { icon: string; text: string; kind: string }

export const S = {
  session: undefined as string | undefined,
  title: '',
  brief: '',
  updates: [] as Update[],
  cwd: '',
  wpm: 100,
  mult: 1,
  mode: 'implement' as 'implement' | 'tour',

  started: false,
  playing: false,
  links: 0,
  disconnected: false,
  finished: false,
  ended: false,
  held: [] as (() => void)[],
  inbox: undefined as string | undefined,
  inboxRaw: false,
  chatting: false,
  chatWaiter: undefined as ((msg: string, raw?: boolean) => void) | undefined,
  answering: false,
  quiet: false,
  resumed: false, // a saved view was restored: the agent's re-sent stop replaces its copy
  attachment: undefined as Selection | undefined,
  waiting: false,
  waitQueue: [] as (() => void)[],

  plan: [] as PlanItem[],
  trail: [] as { path: string; kind: string; line: number }[],
  touched: new Map<string, string>(),
  log: [] as LogLine[],
  chat: [] as ChatMsg[],

  stops: [] as Stop[],
  stopView: undefined as number | undefined,
  showWaiter: undefined as (() => void) | undefined,
  diagram: undefined as { spec: any; render: import('./diagram').Rendered } | undefined,
};

export function reset() {
  Object.assign(S, {
    session: undefined, title: '', brief: '', updates: [],
    started: false, playing: false, links: 0, disconnected: false, finished: false, ended: false,
    held: [], inbox: undefined, inboxRaw: false, chatting: false, chatWaiter: undefined, answering: false,
    waiting: false, waitQueue: [], quiet: false, attachment: undefined, resumed: false,
    plan: [], trail: [], touched: new Map(), log: [], chat: [], mult: 1,
    stops: [], stopView: undefined, showWaiter: undefined, diagram: undefined, mode: 'implement',
  });
}
