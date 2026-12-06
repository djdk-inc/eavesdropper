#!/usr/bin/env node
// A second participant for WhatsApp call tests: a throwaway Chrome (its own temporary profile, never your
// browser) joins a WhatsApp call link from the web, its microphone fed from a WAV file, so the call has a far
// side that talks. Driven over the Chrome DevTools Protocol; no dependencies.
//
//   node test/whatsapp_guest.mjs <call link> <speech.wav> [--seconds N] [--explore]
//
// --explore opens the link and prints the page's text and buttons instead of joining.
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const [link, wav] = process.argv.slice(2);
const flag = (name, fallback) => { const i = process.argv.indexOf(name); return i > 0 ? process.argv[i + 1] : fallback; };
const seconds = Number(flag("--seconds", "40"));
const explore = process.argv.includes("--explore");
if (!link || !wav) { console.error("usage: whatsapp_guest.mjs <call link> <speech.wav> [--seconds N] [--explore]"); process.exit(2); }

const CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const PORT = 9400 + Math.floor(Math.random() * 400);
const profile = mkdtempSync(join(process.env.TMPDIR || tmpdir(), "wa-guest-"));
const chrome = spawn(CHROME, [
  `--user-data-dir=${profile}`, `--remote-debugging-port=${PORT}`, "--no-first-run", "--no-default-browser-check",
  "--use-fake-ui-for-media-stream", "--use-fake-device-for-media-stream", `--use-file-for-fake-audio-capture=${resolve(wav)}`,
  "--autoplay-policy=no-user-gesture-required",
  // The audio service's sandbox can't open the WAV, and the fake mic then sends silence (measured -180 dB in the page).
  "--disable-features=AudioServiceSandbox,AudioServiceOutOfProcess", "--window-size=1100,800", link,
], { stdio: "ignore" });
const quit = () => { try { chrome.kill("SIGTERM"); } catch {} setTimeout(() => rmSync(profile, { recursive: true, force: true }), 1500); };
process.on("SIGINT", () => { quit(); process.exit(130); });
process.on("SIGTERM", () => { quit(); process.exit(143); });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function page() {
  for (let i = 0; i < 50; i++) {
    try {
      const targets = await (await fetch(`http://127.0.0.1:${PORT}/json`)).json();
      const t = targets.find((t) => t.type === "page" && t.url.includes("whatsapp"));
      if (t) return t.webSocketDebuggerUrl;
    } catch {}
    await sleep(300);
  }
  throw new Error("Chrome never opened the call link");
}

const ws = new WebSocket(await page());
await new Promise((r) => ws.addEventListener("open", r, { once: true }));
let id = 0;
const pending = new Map();
ws.addEventListener("message", (e) => { const m = JSON.parse(e.data); if (pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); } });
const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
const evaluate = async (expr) => (await send("Runtime.evaluate", { expression: expr, returnByValue: true, awaitPromise: true })).result?.result?.value;

const describe = `(() => ({ url: location.href, text: document.body.innerText.slice(0, 1500),
  buttons: [...document.querySelectorAll('button, [role=button], a, input')].map(b => (b.innerText || b.value || b.placeholder || b.getAttribute('aria-label') || '').trim()).filter(Boolean).slice(0, 40) }))()`;
// Clicks the first visible control whose label matches, filling any name field first.
const clickLabel = (pattern) => `(() => {
  const name = document.querySelector('input[type=text], input:not([type])');
  if (name && !name.value) { const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set; set.call(name, 'Test Guest'); name.dispatchEvent(new Event('input', { bubbles: true })); }
  const el = [...document.querySelectorAll('button, [role=button], a')].find(b => ${pattern}.test((b.innerText || b.getAttribute('aria-label') || '').trim()) && b.offsetParent);
  if (!el) return null; el.click(); return (el.innerText || el.getAttribute('aria-label')).trim();
})()`;

await sleep(6000);
if (explore) {
  console.log(JSON.stringify(await evaluate(describe), null, 2));
  quit();
  process.exit(0);
}
// Walk the web join flow: continue in the browser, give a name, join.
for (let step = 0; step < 8; step++) {
  const clicked = await evaluate(clickLabel(/^(join( call| now)?|continue( in| on)? (the )?(browser|web)|join (from|in) (the )?browser|ask to join|continue)$/i));
  console.log(`step ${step}: ${clicked ?? "nothing to click"}`);
  await sleep(3000);
  const state = await evaluate(describe);
  if (/leave|end call|mute|waiting for/i.test(state.buttons.join(" ") + state.text) && !clicked) break;
}
// A web guest waits in the lobby until the host approves it (WhatsApp always asks for guests without an account).
const lobby = /let you in|asked to join|waiting for (the )?host/i;
let admitted = false;
for (let waited = 0; waited < 180 && !admitted; waited += 2) {
  const state = await evaluate(describe);
  admitted = !lobby.test(state.text) && /mute|leave|end|camera/i.test(state.buttons.join(" "));
  if (waited % 20 === 0) console.log(`waiting to be let in: ${state.text.split("\n")[0]}`);
  if (!admitted) await sleep(2000);
}
if (!admitted) { console.log("never let in"); quit(); process.exit(1); }
// Guests can come in muted: unmute, then report the controls so a silent far side is easy to explain.
const unmuted = await evaluate(clickLabel(/^(unmute|turn on (the )?mic(rophone)?|unmute microphone)$/i));
if (unmuted) console.log(`clicked ${unmuted}`);
console.log(`controls: ${(await evaluate(describe)).buttons.join(" | ")}`);
console.log(`admitted; in the call for ${seconds} s`);
await sleep(seconds * 1000);
quit();
process.exit(0);
