import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

type PageState = { url: string; text: string; buttons: string[] };
type Target = { type: string; url: string; webSocketDebuggerUrl: string };
type Reply = { id: number; result?: { result?: { value?: unknown } } };

const CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const JOIN = /^(join( call| now)?|continue( in| on)? (the )?(browser|web)|join (from|in) (the )?browser|ask to join|continue)$/i;
const UNMUTE = /^(unmute|turn on (the )?mic(rophone)?|unmute microphone)$/i;
const LOBBY = /let you in|asked to join|waiting for (the )?host/i;
const IN_CALL = /mute|leave|end|camera/i;

const [link, wav] = process.argv.slice(2);
const option = (name: string, fallback: string): string => {
  const index = process.argv.indexOf(name);
  return index > 0 ? (process.argv[index + 1] ?? fallback) : fallback;
};
const seconds = Number(option("--seconds", "40"));
const explore = process.argv.includes("--explore");
if (!link || !wav) {
  console.error("usage: bun whatsapp_guest.ts <call link> <speech.wav> [--seconds N] [--explore]");
  process.exit(2);
}

const profile = mkdtempSync(join(process.env.TMPDIR ?? tmpdir(), "wa-guest-"));
const chrome = spawn(
  CHROME,
  [
    `--user-data-dir=${profile}`,
    "--remote-debugging-port=0",
    "--no-first-run",
    "--no-default-browser-check",
    "--use-fake-ui-for-media-stream",
    "--use-fake-device-for-media-stream",
    `--use-file-for-fake-audio-capture=${resolve(wav)}`,
    "--autoplay-policy=no-user-gesture-required",
    "--disable-features=AudioServiceSandbox,AudioServiceOutOfProcess",
    "--window-size=1100,800",
    link,
  ],
  { stdio: "ignore" },
);
const quit = (): void => {
  chrome.kill("SIGTERM");
  setTimeout(() => rmSync(profile, { recursive: true, force: true }), 1500);
};
process.on("SIGINT", () => {
  quit();
  process.exit(130);
});
process.on("SIGTERM", () => {
  quit();
  process.exit(143);
});

const sleep = (ms: number): Promise<void> => new Promise((done) => setTimeout(done, ms));

async function devtoolsPort(): Promise<number> {
  const file = join(profile, "DevToolsActivePort");
  for (let attempt = 0; attempt < 50; attempt++) {
    if (existsSync(file)) return Number(readFileSync(file, "utf8").split("\n")[0]);
    await sleep(300);
  }
  throw new Error("Chrome never opened its DevTools port");
}

async function pageSocket(port: number): Promise<string> {
  for (let attempt = 0; attempt < 50; attempt++) {
    const targets = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()) as Target[];
    const page = targets.find((target) => target.type === "page" && target.url.includes("whatsapp"));
    if (page) return page.webSocketDebuggerUrl;
    await sleep(300);
  }
  throw new Error("Chrome never opened the call link");
}

const socket = new WebSocket(await pageSocket(await devtoolsPort()));
await new Promise((done) => socket.addEventListener("open", done, { once: true }));
let nextId = 0;
const pending = new Map<number, (reply: Reply) => void>();
socket.addEventListener("message", (event: MessageEvent) => {
  const reply = JSON.parse(String(event.data)) as Reply;
  pending.get(reply.id)?.(reply);
  pending.delete(reply.id);
});
const send = (method: string, params: object): Promise<Reply> =>
  new Promise((done) => {
    nextId += 1;
    pending.set(nextId, done);
    socket.send(JSON.stringify({ id: nextId, method, params }));
  });
const evaluate = async <T>(expression: string): Promise<T> =>
  (await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true })).result?.result?.value as T;

const describe = `(() => ({ url: location.href, text: document.body.innerText.slice(0, 1500),
  buttons: [...document.querySelectorAll('button, [role=button], a, input')]
    .map(b => (b.innerText || b.value || b.placeholder || b.getAttribute('aria-label') || '').trim())
    .filter(Boolean).slice(0, 40) }))()`;
const clickLabel = (pattern: RegExp): string => `(() => {
  const name = document.querySelector('input[type=text], input:not([type])');
  if (name && !name.value) {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(name, 'Test Guest');
    name.dispatchEvent(new Event('input', { bubbles: true }));
  }
  const el = [...document.querySelectorAll('button, [role=button], a')]
    .find(b => ${pattern}.test((b.innerText || b.getAttribute('aria-label') || '').trim()) && b.offsetParent);
  if (!el) return null;
  el.click();
  return (el.innerText || el.getAttribute('aria-label')).trim();
})()`;
const state = (): Promise<PageState> => evaluate<PageState>(describe);

await sleep(6000);
if (explore) {
  console.log(JSON.stringify(await state(), null, 2));
  quit();
  process.exit(0);
}
for (let step = 0; step < 8; step++) {
  const clicked = await evaluate<string | null>(clickLabel(JOIN));
  console.log(`step ${step}: ${clicked ?? "nothing to click"}`);
  await sleep(3000);
  const page = await state();
  if (/leave|end call|mute|waiting for/i.test(page.buttons.join(" ") + page.text) && !clicked) break;
}
let admitted = false;
for (let waited = 0; waited < 180 && !admitted; waited += 2) {
  const page = await state();
  admitted = !LOBBY.test(page.text) && IN_CALL.test(page.buttons.join(" "));
  if (waited % 20 === 0) console.log(`waiting to be let in: ${page.text.split("\n")[0]}`);
  if (!admitted) await sleep(2000);
}
if (!admitted) {
  console.log("never let in");
  quit();
  process.exit(1);
}
const unmuted = await evaluate<string | null>(clickLabel(UNMUTE));
if (unmuted) console.log(`clicked ${unmuted}`);
console.log(`controls: ${(await state()).buttons.join(" | ")}`);
console.log(`admitted; in the call for ${seconds} s`);
await sleep(seconds * 1000);
quit();
process.exit(0);
