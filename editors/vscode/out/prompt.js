"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.NOT_RUN = exports.ASKED = exports.NEXT = exports.ended = exports.contTour = exports.cont = exports.relayed = exports.editInterrupted = exports.interrupted = exports.tool = void 0;
exports.switchMode = switchMode;
exports.selection = selection;
// Messages the editor sends the agent at runtime (same wording as lua/pairup/prompt.lua).
const tool = (name) => 'the pairup `' + name + '` tool';
exports.tool = tool;
function switchMode(mode, text) {
    if (mode === 'tour') {
        return 'MODE: tour. The user switched you to tour mode. They want to understand: '
            + (text || 'the code you have been working on')
            + `\nFollow the tour rules: prepare, ${(0, exports.tool)('diagram')}, ${(0, exports.tool)('plan')} (this replaces the current plan panel), then ${(0, exports.tool)('show')} one stop at a time.`;
    }
    return 'MODE: implement. The user switched you to implement mode. '
        + (text ? 'They want: ' + text : 'Implement the change discussed in the brief.')
        + `\nFollow the implement rules: call ${(0, exports.tool)('plan')} first (this replaces the tour outline), then make the changes with ${(0, exports.tool)('edit')}/${(0, exports.tool)('write')}.`;
}
const interrupted = (msg) => 'NOT EXECUTED: the user paused you to talk. They say:\n\n' + msg
    + `\n\nAnswer them with ${(0, exports.tool)('say')} (it returns their reply). Keep talking with say until they tell you to continue, then re-issue this call if it is still appropriate.`;
exports.interrupted = interrupted;
const editInterrupted = (msg, typed, total) => `NOT APPLIED: the user interrupted you while this edit was being typed (${typed} of ${total} characters typed; `
    + `the file was rolled back to its state before the edit). They say:\n\n${msg}\n\nAnswer them with ${(0, exports.tool)('say')}. `
    + 'When they tell you to continue, re-issue the edit if it is still appropriate.';
exports.editInterrupted = editInterrupted;
const relayed = (msg) => "Message from the main conversation (the user's design session):\n\n" + msg
    + `\n\nTake it into account now: adjust what you are doing, re-plan with ${(0, exports.tool)('plan')} if the plan no longer fits, and narrate what changes.`;
exports.relayed = relayed;
/** The user selected code in the editor and says something about it. */
function selection(sel, text) {
    let fence = '```';
    while (sel.text.includes(fence))
        fence += '`';
    return 'The user selected this code in their editor and says something about it.\n\n'
        + `File: ${sel.rel}, lines ${sel.s}-${sel.e}\n${fence}${sel.lang}\n${sel.text}\n${fence}\n\nTheir message:\n\n${text}`;
}
exports.cont = 'The user says: continue. Resume the work where you left off (re-issue any call that was rejected if it is still appropriate).';
exports.contTour = 'The user says: continue. Resume the tour: show the next stop (or re-show the stop you were on if your answer took the screen elsewhere).';
exports.ended = 'The user ended this pairup session (the normal way a session finishes). Stop now: do not '
    + 'call any more tools. Your final reply goes back to the main conversation: start it with "Session '
    + 'ended by the user." and then give your summary (what was built or shown, decisions, anything left open).';
exports.NEXT = 'The user read this stop and pressed next. Continue with the next stop right away (or, if this was the last one, wrap up the tour).';
exports.ASKED = 'They asked this while looking at the stop above. Answer with say (keep it short; call show if answering needs other code on screen). When they tell you to continue, carry on with the tour from where you were.';
exports.NOT_RUN = '\n\nThis call was NOT executed so you can take this into account first; re-issue it if it is still appropriate.';
