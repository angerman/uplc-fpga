// Microseconds, from bench/results.json. BLAKE2b has no routed bitstream, so it uses the 16 MHz board clock.
const DATA = {
  escrow:  { t: 0.039, c: 2, f: '50.76 MHz', run: 15.54, cold: 55.12, pluc: 4951.58, py: 206.75, cek: 1922.42 },
  vesting: { t: 0.044, c: 2, f: '45.63 MHz', run: 14.62, cold: 51.42, pluc: 5377.83, py: 108.62, cek: 1014.95 },
  fib36:   { t: 0.743, c: 38, f: '51.12 MHz', run: 11.54, cold: 42.17, pluc: 5183.54, py: 901.42, cek: 47417.06 },
  sha:     { t: 3.255, c: 140, f: '43.01 MHz', run: 16.5, cold: 56.96, pluc: 5886.96, py: 54.5, cek: 552.09 },
  b2b:     { t: 97.25, c: 1556, f: '16 MHz', run: 15.71, cold: 50.09, pluc: 4613.33, py: 50.54, cek: 1267.31 },
};
const NAME = { run: 'uplcrane JIT', cold: 'uplcrane, cold', pluc: 'pluc', py: 'ref_cek.py', cek: 'CEK machine' };
const NOTE = {
  run: 'uplcrane is timed on Apple Silicon with compilation excluded.',
  cold: 'uplcrane is timed on Apple Silicon, decoding and compiling first.',
  pluc: 'pluc is timed end to end on Apple Silicon, process start included.',
  py: 'ref_cek.py is the Python reference evaluator on Apple Silicon.',
  cek: 'The CEK machine runs on the same chip',
};
const USB = 200;
const $ = (id) => document.getElementById(id);
const near = (us) => (us < 1000 ? `~${Math.round(us)} µs` : `~${(us / 1000).toFixed(2)} ms`);
const fmt = (us) => (us < 1 ? `${Math.floor(us * 1000 + 0.4999)} ns` : us < 1000 ? `${us.toFixed(2)} µs` : `${(us / 1000).toFixed(2)} ms`);

function update() {
  const w = document.querySelector('[name=w]:checked').value, o = document.querySelector('[name=o]:checked').value;
  const d = DATA[w], usb = $('usb').checked;
  const a = d.t + (usb ? USB : 0), b = d[o] + (usb && o === 'cek' ? USB : 0);
  const win = a <= b, r = win ? b / a : a / b;
  $('ratio').textContent = (r >= 1000 ? Math.round(r).toLocaleString('en-US') : r.toFixed(1)) + '×';
  $('verb').textContent = win ? 'faster' : 'slower';
  document.querySelector('.ring').classList.toggle('lost', !win);
  $('nb').textContent = NAME[o];
  $('ta').textContent = usb ? near(a) : fmt(a);
  $('tb').textContent = usb && o === 'cek' ? near(b) : fmt(b);
  const pos = (t) => ((Math.log10(t) + 2) / 7) * 100 + '%';
  $('ba').style.width = pos(a); $('bb').style.width = pos(b);
  const other = o === 'cek' ? `${NOTE.cek} at ${w === 'b2b' ? '16' : '34.17'} MHz.` : NOTE[o];
  $('fine').textContent = `Log scale. Gates take ${d.c.toLocaleString('en-US')} cycles at ${d.f}. ${other} ` +
    (usb ? 'USB adds about 0.2 ms per call.' : 'USB and argument loading are not counted.');
}
$('form').addEventListener('change', update);
update();
