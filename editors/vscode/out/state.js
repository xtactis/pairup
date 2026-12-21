"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.S = void 0;
exports.reset = reset;
exports.S = {
    session: undefined,
    title: '',
    brief: '',
    updates: [],
    cwd: '',
    wpm: 100,
    mult: 1,
    mode: 'implement',
    started: false,
    playing: false,
    links: 0,
    disconnected: false,
    finished: false,
    ended: false,
    held: [],
    inbox: undefined,
    inboxRaw: false,
    chatting: false,
    chatWaiter: undefined,
    answering: false,
    quiet: false,
    resumed: false, // a saved view was restored: the agent's re-sent stop replaces its copy
    attachment: undefined,
    waiting: false,
    waitQueue: [],
    plan: [],
    trail: [],
    touched: new Map(),
    log: [],
    chat: [],
    stops: [],
    stopView: undefined,
    showWaiter: undefined,
    diagram: undefined,
};
function reset() {
    Object.assign(exports.S, {
        session: undefined, title: '', brief: '', updates: [],
        started: false, playing: false, links: 0, disconnected: false, finished: false, ended: false,
        held: [], inbox: undefined, inboxRaw: false, chatting: false, chatWaiter: undefined, answering: false,
        waiting: false, waitQueue: [], quiet: false, attachment: undefined, resumed: false,
        plan: [], trail: [], touched: new Map(), log: [], chat: [], mult: 1,
        stops: [], stopView: undefined, showWaiter: undefined, diagram: undefined, mode: 'implement',
    });
}
