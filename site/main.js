// Jott landing page. No dependencies, no network requests.

const REPO_URL = "https://github.com/quik2/jott";

document.querySelectorAll("[data-repo]").forEach((a) => (a.href = REPO_URL));
document.querySelectorAll("[data-download]").forEach((a) => (a.href = `${REPO_URL}/releases/latest`));

const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/* ---------- Nav hairline once the page scrolls ---------- */
const nav = document.querySelector(".nav");
const onScroll = () => nav.classList.toggle("is-scrolled", scrollY > 4);
addEventListener("scroll", onScroll, { passive: true });
onScroll();

/* ---------- Scroll reveals ---------- */
// Visuals settle in as you scroll; controls (arrows, buttons) are simply there, never half-faded.
document.querySelectorAll(".section .sub, .apps-stage, .closer-icon")
  .forEach((el) => el.classList.add("reveal"));
// Section headlines come in word by word, line by line (two-tone: .h-a ink, .h-b grey).
// The h2 keeps its text for screen readers via aria-label.
document.querySelectorAll(".section h2").forEach((h) => {
  h.setAttribute("aria-label", h.textContent.trim().replace(/\s+/g, " "));
  let n = 0;
  const lines = h.querySelectorAll(".h-a, .h-b");
  (lines.length ? [...lines] : [h]).forEach((line) => {
    const words = line.textContent.trim().split(/\s+/);
    line.textContent = "";
    line.setAttribute("aria-hidden", "true");
    words.forEach((w, i) => {
      const s = document.createElement("span");
      s.className = "wd"; s.style.setProperty("--wi", n++); s.textContent = w;
      line.append(s, i < words.length - 1 ? " " : "");
    });
  });
  h.classList.add("words");
});
// Where the browser has scroll timelines, CSS ties the reveals to the scroll itself (html.sdt).
// Elsewhere they play once as the element's top crosses into the lower fifth of the screen.
if (!reduceMotion && CSS.supports?.("animation-timeline: view()")) {
  document.documentElement.classList.add("sdt");
} else {
  const revealer = new IntersectionObserver((entries) => {
    for (const e of entries) if (e.isIntersecting) {
      e.target.classList.add("in"); revealer.unobserve(e.target);
    }
  }, { rootMargin: "0px 0px -18% 0px" });
  document.querySelectorAll(".reveal, .words").forEach((el) => revealer.observe(el));
}

/* ---------- App icons: lean toward the cursor, bounce when pressed ---------- */
// Uses the individual `rotate`, `translate` and `scale` properties so it never fights the
// load-in / reveal animations, which own `transform`.
const finePointer = matchMedia("(hover: hover) and (pointer: fine)").matches;
const BOUNCE = "linear(0, 0.0537, 0.1908, 0.3763, 0.579, 0.7738, 0.9427, 1.075, 1.1663, 1.2176, 1.2336, 1.2217, 1.1901, 1.147, 1.0996, 1.054, 1.0143, 0.9832, 0.9616, 0.9494, 0.9454, 0.948, 0.9553, 0.9654, 0.9764, 0.9871, 0.9964, 1.0038, 1.0089, 1.0118, 1.0128, 1.0122, 1.0105, 1.0082, 1.0056, 1.0031, 1.0009, 0.9992, 0.998, 0.9973, 1)";

function iconLife(el) {
  if (reduceMotion) return;
  el.draggable = false;

  // Press: squish. Release: spring back with a bounce.
  let squish = null;
  const scaleNow = () => parseFloat(getComputedStyle(el).scale) || 1;
  el.addEventListener("pointerdown", () => {
    squish?.cancel();
    squish = el.animate([{ scale: scaleNow() }, { scale: 0.88 }], { duration: 140, easing: "cubic-bezier(0.23, 1, 0.32, 1)", fill: "forwards" });
  });
  const release = () => {
    if (!squish) return;
    const from = scaleNow(); squish.cancel(); squish = null;
    el.animate([{ scale: from }, { scale: 1 }], { duration: 650, easing: BOUNCE });
  };
  el.addEventListener("pointerup", release);
  el.addEventListener("pointerleave", release);
  el.addEventListener("pointercancel", release);

  if (!finePointer) return;
  // Tilt: a small damped spring chasing the cursor, only while the icon is on screen.
  const MAX = 14, REACH = 520; // degrees, px
  let tx = 0, ty = 0, x = 0, y = 0, vx = 0, vy = 0, raf = 0, last = 0, onScreen = false;
  const step = (now) => {
    const dt = Math.min(0.032, (now - (last || now)) / 1000); last = now;
    const K = 170, C = 17; // stiffness, damping (about 0.65 of critical)
    vx += (K * (tx - x) - C * vx) * dt; x += vx * dt;
    vy += (K * (ty - y) - C * vy) * dt; y += vy * dt;
    const ang = Math.hypot(x, y);
    el.style.rotate = ang < 0.01 ? "" : `${(-y / ang).toFixed(4)} ${(x / ang).toFixed(4)} 0 ${ang.toFixed(2)}deg`;
    el.style.translate = `${(x * 0.18).toFixed(2)}px ${(y * 0.18).toFixed(2)}px`;
    const settled = Math.abs(tx - x) + Math.abs(ty - y) + Math.abs(vx) + Math.abs(vy) < 0.02;
    if (settled) { raf = 0; last = 0; } else raf = requestAnimationFrame(step);
  };
  const kick = () => { if (!raf) raf = requestAnimationFrame(step); };
  addEventListener("pointermove", (e) => {
    if (!onScreen || e.pointerType !== "mouse") return;
    const r = el.getBoundingClientRect();
    const dx = e.clientX - (r.left + r.width / 2), dy = e.clientY - (r.top + r.height / 2);
    const d = Math.hypot(dx, dy), pull = Math.max(0, 1 - d / (REACH * 2)); // fades out far away
    const k = Math.min(1, d / REACH) * pull * MAX / (d || 1);
    tx = dx * k; ty = dy * k; kick();
  }, { passive: true });
  document.documentElement.addEventListener("pointerleave", () => { tx = ty = 0; kick(); });
  new IntersectionObserver(([e]) => { onScreen = e.isIntersecting; if (!onScreen) { tx = ty = 0; kick(); } }).observe(el);
}
document.querySelectorAll(".hero-icon, .closer-icon").forEach(iconLife);

/* ---------- Visibility gate: animations only run while on screen ---------- */
function watch(el) {
  const gate = { on: false, waiters: [] };
  const flush = () => { if (gate.on && !document.hidden) { gate.waiters.forEach((r) => r()); gate.waiters = []; } };
  new IntersectionObserver(([e]) => { gate.on = e.isIntersecting; flush(); }, { threshold: 0.2 }).observe(el);
  document.addEventListener("visibilitychange", flush);
  gate.ready = () => (gate.on && !document.hidden ? Promise.resolve() : new Promise((r) => gate.waiters.push(r)));
  gate.live = () => gate.on && !document.hidden;
  return gate;
}

/* ---------- The pill: the app's bead math (FlowPillCore.swift), scaled 1.6x ---------- */
const BEADS = 9, MIN_H = 3 * 1.6, MAX_H = 14 * 1.6;
const envelope = (i) => { const d = (i - (BEADS - 1) / 2) / ((BEADS - 1) / 2); return 1 - 0.55 * d * d; };
const wobble = (i, t) => 0.85 + 0.15 * Math.sin(2 * Math.PI * (t * (1.3 + 0.17 * ((i * 5) % 7)) + ((i * 3) % 5) / 5));
const ripple = (i, t) => 0.5 + 0.5 * Math.sin(2 * Math.PI * (t / 1.6 - i * 0.09));
const sweep = (i, t) => {
  const p = (t % 1.25) / 1.25, centre = -2.5 + p * (BEADS - 1 + 5), d = i - centre;
  return Math.exp((-d * d) / 2.4);
};

function makePill(root) {
  const beadsEl = root.querySelector(".beads");
  const glass = root.querySelector(".pill-glass");
  const beads = Array.from({ length: BEADS }, () => {
    const b = document.createElement("i"); b.className = "bead"; beadsEl.appendChild(b); return b;
  });
  let target = 0, level = 0, raf = 0, last = 0;
  const frame = (now) => {
    const t = now / 1000, dt = Math.min(0.05, (now - (last || now)) / 1000); last = now;
    const state = root.dataset.state;
    // attack 0.45 / release 0.12 per 60 Hz frame, as in the app
    const k = target > level ? 0.45 : 0.16;
    level += (target - level) * (1 - Math.pow(1 - k, dt * 60));
    for (let i = 0; i < BEADS; i++) {
      let h, o;
      if (state === "think") {
        const b = sweep(i, t);
        h = MIN_H + (MAX_H * 0.5 - MIN_H) * b; o = 0.45 + 0.55 * b;
      } else {
        h = Math.min(MAX_H, MIN_H + (MAX_H - MIN_H) * level * envelope(i) * wobble(i, t) + 1.25 * 1.6 * ripple(i, t) * (1 - level));
        o = 0.55 + 0.45 * level;
      }
      beads[i].style.height = h.toFixed(2) + "px";
      beads[i].style.opacity = o.toFixed(3);
    }
    glass.style.setProperty("--glow", (state === "listen" ? 0.18 + 0.5 * level : 0).toFixed(3));
    raf = requestAnimationFrame(frame);
  };
  return {
    set state(s) { root.dataset.state = s; },
    set level(v) { target = v; },
    start() { if (!raf) { last = 0; raf = requestAnimationFrame(frame); } },
    stop() { cancelAnimationFrame(raf); raf = 0; },
  };
}

/* ---------- Hero: hold fn, talk, the reply lands in Messages (typed, never sent) ---------- */
const HERO_SCRIPTS = [
  {
    said: "*um ok so i get off at like five thirty, then i gotta drop the dog at my mom's, so ~probably ~like ~six ~fifteen, ~no ~wait six thirty, *and *uh i can grab the ice and the speaker",
    out: ["off at 5:30, gotta drop the dog at my moms so 6:30? i'll grab ice + the speaker"],
    // Not dictated: Jott adds it from context and how you text, a beat after the words land.
    // (Not 🫡: macOS 26's Apple Color Emoji ships that glyph cut in half, in every app.)
    tone: "🤙",
  },
];

function wordsFrom(text) {
  // *word is filler, ~word was taken back mid-sentence: both get struck out.
  return text.split(" ").map((w) => ({ w: w.replace(/^[*~]/, ""), filler: /^[*~]/.test(w) }));
}

async function runHero() {
  const stage = document.getElementById("hero-stage");
  const body = document.getElementById("hero-input");
  const caret = body.querySelector(".caret");
  const said = document.getElementById("hero-said");
  const line = said.querySelector(".said-line");
  const key = document.getElementById("hero-key");
  const pill = makePill(document.getElementById("hero-pill"));
  const win = stage.querySelector(".hero-win");
  const EASE = "cubic-bezier(0.23, 1, 0.32, 1)";

  // Words are typed in front of the caret, so it always sits at the end; Jott's emoji pops in
  // last. When the draft wraps, the field eases taller (the window itself never changes size).
  const field = body.parentElement;
  const fitField = () => {
    const pad = parseFloat(getComputedStyle(field).paddingTop) * 2;
    field.style.height = Math.max(32, body.offsetHeight + pad) + "px";
  };
  // Every pause in a take goes through wait(), so a visitor pressing fn can cut in at any beat.
  const ABORT = Symbol("abort");
  let cut = () => {}, cutP;
  const arm = () => { cutP = new Promise((_, rej) => (cut = () => rej(ABORT))); cutP.catch(() => {}); };
  arm();
  const wait = (ms) => Promise.race([sleep(ms), cutP]);

  const typeDraft = async (text) => {
    const typed = document.createElement("p");
    typed.className = "hm-typed";
    typed.append(caret);
    body.append(typed);
    for (const w of text.split(" ")) {
      const s = document.createElement("span");
      s.className = "w"; s.textContent = w + " ";
      typed.insertBefore(s, caret);
      fitField();
      if (!reduceMotion) await wait(34);
    }
    return typed;
  };
  const addTone = (typed, tone, pop) => {
    const e = document.createElement("span");
    if (pop) e.className = "hm-emo";
    e.textContent = tone;
    typed.insertBefore(e, caret);
    fitField();
  };

  if (reduceMotion) {
    // Finished frame: the reply is typed, the pill is back at rest.
    for (const s of HERO_SCRIPTS) { const t = await typeDraft(s.out.join(" ")); if (s.tone) addTone(t, s.tone, false); }
    return;
  }

  // The caption is a one-line ticker: centred while short, then pinned right so new words
  // arrive on the right and the oldest slide off under the left fade. Every change glides (FLIP).
  const placeLine = (change) => {
    const before = line.getBoundingClientRect().left;
    change?.();
    line.style.right = Math.max(0, (said.clientWidth - line.scrollWidth) / 2) + "px";
    const dx = before - line.getBoundingClientRect().left;
    if (Math.abs(dx) > 0.5) line.animate([{ transform: `translateX(${dx}px)` }, { transform: "none" }], { duration: 320, easing: EASE });
  };

  const gate = watch(stage);
  document.addEventListener("visibilitychange", () => { if (document.hidden) pill.stop(); });

  // The key looks pressed while the demo holds it or while you do.
  let scriptDown = false, youDown = false;
  const syncKey = () => key.classList.toggle("is-down", scriptDown || youDown);

  // One take. `hold` is null when the demo plays itself; when you hold fn it's
  // { down, up }: the words stream while you hold, and catch up at once if you let go early.
  async function take(script, hold) {
    pill.start();

    // Press and hold fn: the pill grows into listening.
    line.textContent = "";
    line.style.right = "50%";
    said.classList.remove("is-clean", "is-gone");
    scriptDown = true; syncKey();
    await wait(120);
    pill.state = "listen"; pill.level = 0.05;
    await wait(420);
    said.classList.add("is-on");

    // Talking (about 130 ms a word, a beat at commas, fillers a touch quicker): each word
    // lifts the beads and lands on the right of the caption.
    for (const { w, filler } of wordsFrom(script.said)) {
      const s = document.createElement("span");
      s.className = "w" + (filler ? " f" : ""); s.textContent = w;
      placeLine(() => line.append(s));
      if (hold && !hold.down) { scriptDown = false; syncKey(); pill.level = 0.3; await wait(20); continue; }
      pill.level = filler ? 0.35 : 0.6 + Math.random() * 0.4;
      await wait(60);
      pill.level = 0.04 + Math.random() * 0.1;
      await wait((filler ? 45 : 60 + Math.random() * 25) + (/,$/.test(w) ? 90 : 0));
    }
    pill.level = 0;
    if (hold) {
      // Still holding after the last word? It keeps listening until you let go.
      await Promise.race([hold.up, cutP]);
      scriptDown = false; syncKey();
      await wait(160);
    } else await wait(380);

    // Let go: the struck words drop out, the line sinks into the pill, the clean text types in.
    scriptDown = false; syncKey();
    pill.state = "think";
    said.classList.add("is-clean");
    await wait(300);
    placeLine(() => line.querySelectorAll(".f").forEach((f) => f.classList.add("gone")));
    await wait(350);
    said.classList.add("is-gone");
    pill.state = "rest";
    const typed = await typeDraft(script.out.join(" "));
    if (script.tone) { await wait(700); addTone(typed, script.tone, true); }
  }

  // You can press fn yourself (or the pill): a tap replays the take now, a hold keeps it
  // listening for as long as you hold. A touch that turns into a scroll does nothing.
  let request = null; // a visitor's press, waiting for the loop: { hold } or { tap: true }
  let pending = 0, hold = null;
  const begin = (req) => { // drop whatever beat we're in; the key stays down into the new take
    request = req; scriptDown = true; syncKey();
    cut(); arm();
  };
  const startTake = (tap) => {
    clearTimeout(pending); pending = 0;
    if (tap) return begin({ tap: true });
    let up; hold = { down: true, up: new Promise((r) => (up = r)) };
    hold.release = () => { hold.down = false; up(); };
    begin({ hold });
  };
  const press = () => {
    if (youDown) return;
    youDown = true; syncKey();
    pending = setTimeout(() => startTake(false), 140); // a beat to tell a hold from a tap or a scroll
  };
  const release = (cancelled) => {
    if (!youDown) return;
    youDown = false; syncKey();
    if (pending) { clearTimeout(pending); pending = 0; if (!cancelled) startTake(true); return; }
    hold?.release(); hold = null;
  };
  key.setAttribute("role", "button");
  key.setAttribute("tabindex", "0");
  key.setAttribute("aria-label", "Replay the dictation. Hold to keep talking.");
  key.removeAttribute("aria-hidden");
  const pillEl = document.getElementById("hero-pill");
  pillEl.classList.add("is-live");
  for (const el of [key, pillEl]) {
    el.addEventListener("pointerdown", (e) => {
      if (e.button !== 0) return;
      if (e.pointerType === "mouse") { e.preventDefault(); el.setPointerCapture(e.pointerId); }
      press();
    });
    el.addEventListener("pointerup", () => release(false));
    el.addEventListener("pointercancel", () => release(true));
    el.addEventListener("lostpointercapture", () => release(false));
    el.addEventListener("contextmenu", (e) => e.preventDefault());
  }
  key.addEventListener("keydown", (e) => {
    if (e.key !== " " && e.key !== "Enter") return;
    e.preventDefault();
    if (!e.repeat) press();
  });
  key.addEventListener("keyup", (e) => { if (e.key === " " || e.key === "Enter") release(false); });
  key.addEventListener("blur", () => release(false));

  let si = 0;
  await sleep(900); // let the page settle in first
  for (;;) {
    const req = request; request = null;
    try {
      if (!req) await Promise.race([gate.ready(), cutP]);
      // Start over: the draft fades out and the caret goes back to the start of the empty field.
      if (req) si = 0;
      if (si === 0 && body.querySelector(".hm-typed")) {
        body.classList.add("is-clearing");
        await wait(req ? 180 : 320);
        body.append(caret);
        body.querySelectorAll(".hm-typed").forEach((p) => p.remove());
        body.classList.remove("is-clearing");
        fitField();
        if (!req) await wait(500);
      }
      await take(HERO_SCRIPTS[si], req?.hold || null);
      si = (si + 1) % HERO_SCRIPTS.length;
      await wait(2400);
      said.classList.remove("is-on");
      await wait(900);
      pill.stop();
      if (si === 0) await wait(2200);
    } catch (e) {
      if (e !== ABORT) throw e;
    }
  }
}

/* ---------- Writes like you: one app at a time, cleaning itself up in place ---------- */
// What you said in each app, trimmed to the telling bits. *word is filler, ~word was taken back.
const SPOKEN = [
  "on checkout clicking pay twice charges twice, *um guard handle submit, disable the button, write ~a ~test, ~no, two tests",
  "*uh deploy failed again, it's the migration, rolling back, priya digs in tomorrow morning, *um tell design launch moves to thursday",
  "hey sam, *um, can we push the review to ~wednesday, ~no ~wait, thursday? i'm still waiting on the numbers",
];
const EMOJI = /\p{Extended_Pictographic}/u;
let SPRING = "cubic-bezier(0.23, 1, 0.32, 1)";
try {
  const s = getComputedStyle(document.documentElement).getPropertyValue("--spring").trim();
  if (s) { document.body.animate([{ opacity: 1 }, { opacity: 1 }], { duration: 1, easing: s }).cancel(); SPRING = s; }
} catch { /* no linear() easing here: keep the curve */ }

// Split a zone's clean output into words once, so they can arrive one by one.
// `code`, @mentions and emoji get their own look (and their own little pop).
function splitClean(zone) {
  let n = 0;
  zone.querySelectorAll("[data-out]").forEach((el) => {
    const words = el.textContent.trim().split(/\s+/);
    el.textContent = "";
    if (el.classList.contains("mw-li")) el.style.setProperty("--bi", n);
    words.forEach((w, i) => {
      const s = document.createElement("span");
      s.className = "w"; s.style.setProperty("--i", n++);
      const tail = i < words.length - 1 ? " " : "";
      const code = w.match(/^`([^`]+)`(.*)$/);
      const inner = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; e.textContent = text; return e; };
      if (code) s.append(inner("code", "", code[1]), code[2] + tail);
      else if (w.startsWith("@")) { const name = w.match(/^@[\w-]+/)[0]; s.append(inner("span", "mention", name), w.slice(name.length) + tail); }
      else if (EMOJI.test(w)) s.append(inner("span", "emo", w), tail);
      else s.textContent = w + tail;
      el.appendChild(s);
    });
  });
  return n;
}

function buildDemo(card) {
  const i = +card.dataset.i;
  const zone = card.querySelector("[data-zone]");
  const words = splitClean(zone);
  const clean = document.createElement("div");
  clean.className = "jot-clean";
  clean.append(...zone.childNodes);
  zone.append(clean);

  if (reduceMotion) return null; // the finished draft, as is

  // The raw words, in grey, in the same spot. Timings feel like talking: fillers drag, commas pause.
  const raw = document.createElement("p");
  raw.className = "jot-raw"; raw.setAttribute("aria-hidden", "true");
  let t = 0, k = 0, j = 0;
  const rawWords = wordsFrom(SPOKEN[i]).map(({ w, filler }, n, all) => {
    const s = document.createElement("span");
    s.className = "rw" + (filler ? " f" : ""); s.textContent = w;
    s.style.setProperty("--t", t + "ms");
    if (filler) s.style.setProperty("--k", k++); else s.style.setProperty("--j", j++);
    t += filler ? 230 : 195;
    if (/[,?.]$/.test(w)) t += 150;
    raw.append(s, n < all.length - 1 ? " " : "");
    return s;
  });
  // How long each word is the newest one: the aqua caret sits on it until the next arrives.
  rawWords.forEach((w, n) => {
    const next = n < rawWords.length - 1 ? parseFloat(rawWords[n + 1].style.getPropertyValue("--t")) : t + 500;
    w.style.setProperty("--dt", next - parseFloat(w.style.getPropertyValue("--t")) + "ms");
  });
  zone.append(raw);
  // The draft ends with the app's own caret: it's typed, never sent.
  [...zone.querySelectorAll("[data-out]")].pop().append(Object.assign(document.createElement("span"), { className: "ccaret" }));

  return {
    card, rawWords, streamMs: t, words,
    fillers: rawWords.filter((s) => s.classList.contains("f")),
    kept: rawWords.filter((s) => !s.classList.contains("f")),
    timers: [], running: false, visible: false, played: false,
  };
}

// Reset a demo to its empty state (nothing said yet).
function blank(d) {
  d.timers.forEach(clearTimeout); d.timers = [];
  d.rawWords.forEach((s) => { s.classList.remove("gone"); s.getAnimations().forEach((a) => a.cancel()); });
  d.card.dataset.jot = "pre";
  d.running = false; d.played = false;
}

// One take: listen (raw words stream in at talking pace), strike the fillers and hold a beat
// so you can see them, drop them and let the rest close up, then the clean text lands in the
// app's own style.
function play(d, onDone) {
  const fromClean = d.card.dataset.jot === "done";
  blank(d);
  d.running = true; d.played = true;
  const at = (ms, fn) => d.timers.push(setTimeout(fn, ms));
  let ms = 0;
  if (fromClean) { d.card.dataset.jot = "clear"; ms = 300; at(ms, () => (d.card.dataset.jot = "pre")); }
  at(ms += 200, () => (d.card.dataset.jot = "listen"));
  at(ms += d.streamMs + 500, () => (d.card.dataset.jot = "strike"));
  at(ms += d.fillers.length * 80 + 320 + 700, () => (d.card.dataset.jot = "drop"));
  at(ms += 300, () => {
    // FLIP: the kept words glide into the gaps the fillers leave
    const before = d.kept.map((s) => s.getBoundingClientRect());
    d.fillers.forEach((s) => s.classList.add("gone"));
    d.kept.forEach((s, n) => {
      const a = before[n], b = s.getBoundingClientRect();
      const dx = a.left - b.left, dy = a.top - b.top;
      if (Math.abs(dx) + Math.abs(dy) > 0.5) {
        s.animate([{ transform: `translate(${dx}px, ${dy}px)` }, { transform: "none" }], { duration: 820, easing: SPRING });
      }
    });
  });
  at(ms += 760, () => (d.card.dataset.jot = "clean"));
  at(ms += d.words * 30 + 240 + 560 + 500, () => { d.card.dataset.jot = "done"; d.running = false; onDone?.(); });
}

// Park a demo on its finished frame (how the cards behind the focused one rest).
function rest(d) {
  d.timers.forEach(clearTimeout); d.timers = [];
  d.rawWords.forEach((s) => { s.classList.remove("gone"); s.getAnimations().forEach((a) => a.cancel()); });
  d.card.dataset.jot = "done";
  d.running = false;
}

function runApps() {
  const section = document.getElementById("styles");
  const stage = document.getElementById("apps-stage");
  const cards = [...stage.querySelectorAll(".app-card")];
  const dots = [...section.querySelectorAll(".dot")];
  const caption = document.getElementById("apps-caption");
  let captionTimer = 0;
  const n = cards.length;
  const demos = cards.map(buildDemo);
  const HOLD = 3500, SETTLE = 650;
  let active = 0, live = false, hovering = false, focused = false, wantNext = false, timer = 0, started = false;
  // True once the focused demo has finished and is only waiting on its hold timer.
  const idle = () => started && !demos[active].running;

  // Place every card: 0 is in focus, -1 / 1 wait either side.
  function layout() {
    cards.forEach((c, k) => {
      const pos = ((k - active + n + 1) % n) - 1;
      c.dataset.pos = pos;
      c.setAttribute("aria-hidden", pos !== 0);
    });
    dots.forEach((dot, k) => dot.setAttribute("aria-current", k === active));
    // The front card's one-liner sits under the deck, swapping with it.
    const line = cards[active].dataset.line;
    if (caption.textContent !== line) {
      if (reduceMotion || !caption.textContent) caption.textContent = line;
      else {
        caption.classList.add("is-swap");
        clearTimeout(captionTimer);
        captionTimer = setTimeout(() => { caption.textContent = line; caption.classList.remove("is-swap"); }, 220);
      }
    }
  }

  const paused = () => !live || hovering || focused || dragging || document.hidden;
  function advanceLater() {
    clearTimeout(timer); wantNext = false;
    if (reduceMotion) return;
    if (paused()) { wantNext = true; return; }
    timer = setTimeout(() => go(active + 1), HOLD);
  }
  function resume() { if (wantNext && !paused()) advanceLater(); }

  function go(i) {
    clearTimeout(timer); wantNext = false;
    active = (i + n) % n;
    layout();
    if (reduceMotion) return;
    started = true;
    demos.forEach((d, k) => k !== active && rest(d));
    const d = demos[active];
    d.timers.forEach(clearTimeout);
    d.timers = [setTimeout(() => play(d, advanceLater), SETTLE)];
  }

  section.querySelectorAll(".arrow").forEach((b) => b.addEventListener("click", () => go(active + +b.dataset.dir)));
  dots.forEach((dot, k) => dot.addEventListener("click", () => go(k)));
  cards.forEach((c, k) => c.addEventListener("click", () => { if (k !== active) go(k); }));
  section.addEventListener("keydown", (e) => {
    if (e.key === "ArrowRight" || e.key === "ArrowLeft") { e.preventDefault(); go(active + (e.key === "ArrowRight" ? 1 : -1)); }
  });

  // Drag the front card sideways: it follows the pointer 1:1 (easing off past half a card),
  // then either carries on to the next app, judged by where the flick would land, or springs
  // home. A mostly vertical move is left to the page scroll.
  let drag = null, dragging = false, swallowClick = false;
  const settleCard = (c) => { c.classList.remove("is-dragging"); c.style.translate = c.style.rotate = ""; };
  stage.addEventListener("pointerdown", (e) => {
    if (e.button !== 0 || drag) return;
    drag = { id: e.pointerId, x0: e.clientX, y0: e.clientY, on: false, card: cards[active], hist: [[e.timeStamp, e.clientX]] };
  });
  stage.addEventListener("pointermove", (e) => {
    if (!drag || e.pointerId !== drag.id) return;
    const dx = e.clientX - drag.x0, dy = e.clientY - drag.y0;
    if (!drag.on) {
      if (Math.abs(dy) > 10 && Math.abs(dy) > Math.abs(dx)) { drag = null; return; }
      if (Math.abs(dx) < 10 || Math.abs(dx) < Math.abs(dy) * 1.2) return;
      drag.on = dragging = true;
      drag.x0 = e.clientX; // start tracking from here so the card doesn't jump
      stage.setPointerCapture(e.pointerId);
      clearTimeout(timer); if (idle()) wantNext = true;
      if (!reduceMotion) drag.card.classList.add("is-dragging");
    }
    const x = e.clientX - drag.x0, w = drag.card.offsetWidth, lim = w * 0.5;
    const ex = Math.abs(x) <= lim ? x : Math.sign(x) * (lim + (Math.abs(x) - lim) * 0.35);
    drag.x = x;
    drag.hist.push([e.timeStamp, e.clientX]);
    if (drag.hist.length > 6) drag.hist.shift();
    if (!reduceMotion) { drag.card.style.translate = `${ex.toFixed(1)}px 0`; drag.card.style.rotate = `${(ex / w * 4).toFixed(2)}deg`; }
  });
  const endDrag = (e) => {
    if (!drag || e.pointerId !== drag.id) return;
    const d = drag; drag = null;
    if (!d.on) return;
    dragging = false; swallowClick = true; setTimeout(() => (swallowClick = false), 0);
    // Velocity over the last ~80 ms (none if the finger paused before letting go), then Apple's
    // projection with its snappier deceleration: where would this flick come to rest?
    const [t1, x1] = d.hist[d.hist.length - 1];
    const [t0, xa] = d.hist.find(([t]) => t1 - t < 80) || d.hist[0];
    const v = t1 > t0 && e.timeStamp - t1 < 60 ? ((x1 - xa) / (t1 - t0)) * 1000 : 0; // px/s
    const rest = d.x + (v / 1000) * 0.99 / (1 - 0.99);
    settleCard(d.card);
    const flick = Math.abs(v) > 350 && Math.sign(v) === Math.sign(d.x); // a quick flick counts even if short
    if (e.type !== "pointercancel" && (flick || Math.abs(rest) > d.card.offsetWidth * 0.3)) go(active + ((flick ? v : rest) < 0 ? 1 : -1));
    else resume();
  };
  stage.addEventListener("pointerup", endDrag);
  stage.addEventListener("pointercancel", endDrag);
  stage.addEventListener("click", (e) => { if (swallowClick) { e.stopPropagation(); e.preventDefault(); } }, true);
  stage.addEventListener("dragstart", (e) => e.preventDefault()); // no ghost-dragging the app icons

  layout();
  if (reduceMotion) return;

  // Inputs grow and shrink as words land. Size the stage once for every card's tallest moment
  // (raw words or clean text), so the page below never moves while the demos play.
  function sizeStage() {
    stage.style.minHeight = "";
    const saved = cards.map((c) => c.dataset.jot);
    let tallest = 0;
    for (const c of cards) {
      for (const st of ["pre", "done"]) { c.dataset.jot = st; tallest = Math.max(tallest, c.scrollHeight); }
    }
    cards.forEach((c, k) => (saved[k] === undefined ? delete c.dataset.jot : (c.dataset.jot = saved[k])));
    const pad = parseFloat(getComputedStyle(stage).paddingTop) + parseFloat(getComputedStyle(stage).paddingBottom);
    stage.style.minHeight = tallest + pad + "px";
  }
  sizeStage();
  document.fonts?.ready.then(sizeStage);
  let resizeT = 0;
  addEventListener("resize", () => { clearTimeout(resizeT); resizeT = setTimeout(sizeStage, 150); });

  // The timer waits while you're pointing at or tabbed into the carousel, or it's off screen.
  if (finePointer) {
    stage.addEventListener("pointerenter", () => { hovering = true; clearTimeout(timer); if (idle()) wantNext = true; });
    stage.addEventListener("pointerleave", () => { hovering = false; resume(); });
  }
  section.addEventListener("focusin", () => { focused = true; clearTimeout(timer); if (idle()) wantNext = true; });
  section.addEventListener("focusout", (e) => { if (!section.contains(e.relatedTarget)) { focused = false; resume(); } });
  document.addEventListener("visibilitychange", resume);

  demos.forEach((d) => (d.card.dataset.jot = "pre"));
  demos.forEach((d, k) => k !== active && rest(d));
  new IntersectionObserver(([e]) => {
    live = e.isIntersecting;
    if (live && !started) { started = true; play(demos[active], advanceLater); }
    if (!live) { clearTimeout(timer); if (idle()) wantNext = true; }
    resume();
  }, { threshold: 0.35 }).observe(stage);
}

/* ---------- Keys: six features in a ghosted keyboard, fn lit ---------- */
function runKeys() {
  const section = document.getElementById("keys");
  const kb = document.getElementById("kb");
  const all = [...kb.querySelectorAll(".k")];
  const tiles = all.filter((k) => k.classList.contains("k-tile"));
  const fn = kb.querySelector(".k-fn");

  // Ghost keys fade with distance from the feature keys; entrance ripples out from fn.
  function shade() {
    const box = (el) => el.getBoundingClientRect();
    const T = tiles.map(box), F = box(fn);
    all.forEach((k) => {
      const r = box(k), cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      const s = Math.hypot(cx - (F.left + F.width / 2), cy - (F.top + F.height / 2));
      k.style.setProperty("--s", Math.round(s * 0.55 + (k.classList.contains("k-tile") ? 160 : 0)));
      if (k.classList.contains("k-tile") || k === fn) return;
      const d = Math.min(...T.map((t) => Math.hypot(Math.max(t.left - cx, 0, cx - t.right), Math.max(t.top - cy, 0, cy - t.bottom))));
      k.style.setProperty("--o", Math.max(0.05, 0.5 - d / 360).toFixed(3));
    });
  }
  shade();
  new ResizeObserver(shade).observe(kb);
  document.fonts?.ready.then(shade);

  if (reduceMotion) { kb.classList.add("in", "settled"); return; }

  // A soft light in the key's colour follows the cursor across the cap (mouse only).
  if (finePointer) tiles.forEach((tile) => {
    const light = document.createElement("span");
    light.className = "kt-light"; light.setAttribute("aria-hidden", "true");
    const glow = document.createElement("i");
    light.append(glow); tile.prepend(light);
    let raf = 0, px = 0, py = 0;
    const paint = () => { raf = 0; glow.style.translate = `${px.toFixed(1)}px ${py.toFixed(1)}px`; };
    const aim = (e) => {
      const r = tile.getBoundingClientRect();
      px = e.clientX - r.left; py = e.clientY - r.top;
      if (!raf) raf = requestAnimationFrame(paint);
    };
    tile.addEventListener("pointerenter", (e) => { if (e.pointerType !== "mouse") return; aim(e); paint(); tile.classList.add("is-lit"); });
    tile.addEventListener("pointermove", (e) => { if (e.pointerType === "mouse") aim(e); });
    tile.addEventListener("pointerleave", () => tile.classList.remove("is-lit"));
  });

  let inView = false;
  const sync = () => section.classList.toggle("is-paused", !inView || document.hidden);
  new IntersectionObserver(([e]) => {
    inView = e.isIntersecting;
    if (inView && !kb.classList.contains("in")) {
      kb.classList.add("in");
      section.classList.add("live");
      setTimeout(() => kb.classList.add("settled"), 1400);
    }
    sync();
  }, { threshold: 0.25 }).observe(kb);
  document.addEventListener("visibilitychange", sync);
}
runApps();
runHero();
runKeys();
