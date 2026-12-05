// Debugs a program on a DotPad server over the run WebSocket: sets breakpoints, answers each stop with the next
// action and checks the stops against the expected "line:name=value" (the last local) list (1-based lines; values optional).
//   node scripts/smoke-debug.mjs http://127.0.0.1:5199 csharp "$code" 2 "stepIn,continue" "2:i=0,6:x=0,2:i=1"
const [url, language, code, breakpoints, actions, expected] = process.argv.slice(2);
const queue = actions.split(',').filter(Boolean);
const stops = [];
const ws = new WebSocket(url.replace(/^http/, 'ws') + '/api/run');
const timer = setTimeout(() => { console.error('timeout'); process.exit(1); }, 120_000);
ws.onopen = () => ws.send(JSON.stringify({
  type: 'run', language, languageVersion: 'latest', code, closeStdin: true, debug: true,
  breakpoints: breakpoints.split(',').filter(Boolean).map((l) => Number(l) - 1),
}));
ws.onmessage = (m) => {
  const e = JSON.parse(m.data);
  if (e.type === 'stopped') {
    const local = e.locals.at(-1);
    const stop = `${e.line + 1}${local ? `:${local.n}=${local.v}` : ''}`;
    console.log(`stopped (${e.reason}) ${stop}  [${e.stack.map((s) => `${s.name}@${s.line + 1}`).join(' < ')}]`);
    stops.push(stop);
    ws.send(JSON.stringify({ type: 'debug', action: queue.shift() ?? 'continue' }));
    return;
  }
  if (e.type !== 'continued') console.log(JSON.stringify(e));
  if (e.type === 'exit') {
    clearTimeout(timer);
    ws.close();
    const want = expected.split(',');
    const ok = e.code === 0 && want.length === stops.length && want.every((w, i) => stops[i] === w || stops[i].split(':')[0] === w);
    console.log(ok ? `ok: ${stops.join(' ')}` : `FAILED: got ${stops.join(' ')}, expected ${want.join(' ')}`);
    process.exit(ok ? 0 : 1);
  }
};
ws.onerror = (e) => { console.error(e.message ?? e); process.exit(1); };
