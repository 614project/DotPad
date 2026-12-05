// Runs a program on a DotPad server over the run WebSocket and checks its output.
//   node scripts/smoke-run.mjs http://127.0.0.1:5199 csharp Release aot 'Console.WriteLine("hi");' hi
const [url, language, configuration, mode, code, expected] = process.argv.slice(2);
const ws = new WebSocket(url.replace(/^http/, 'ws') + '/api/run');
let out = '';
const timer = setTimeout(() => { console.error('timeout'); process.exit(1); }, 600_000);
ws.onopen = () => ws.send(JSON.stringify({ type: 'run', language, languageVersion: 'latest', code, closeStdin: true, configuration, nativeAot: mode === 'aot' }));
ws.onmessage = (m) => {
  const e = JSON.parse(m.data);
  if (e.type === 'stdout') out += e.data;
  else console.log(JSON.stringify(e));
  if (e.type === 'exit') {
    clearTimeout(timer);
    ws.close();
    const ok = e.code === 0 && out.includes(expected);
    console.log(ok ? `ok: ${JSON.stringify(out)}` : `FAILED: ${JSON.stringify(out)}`);
    process.exit(ok ? 0 : 1);
  }
};
ws.onerror = (e) => { console.error(e.message ?? e); process.exit(1); };
