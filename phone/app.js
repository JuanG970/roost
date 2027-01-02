// Roost on your phone (roost-phone.el).  Every page works without this file,
// but for hearing Catch me up: it makes a tap answer at once, refreshes a page
// in place, and reads the rundown out with the phone's own voice.
(() => {
  'use strict';

  // iOS shows :active only on a page that listens for touches.
  addEventListener('touchstart', () => {}, { passive: true });

  // A tap answers at once, and a second one sends nothing more.
  let sending = 0;
  const waiting = () => sending && Date.now() - sending < 55000;
  addEventListener('submit', (event) => {
    if (event.target.method !== 'post') return;
    if (waiting()) { event.preventDefault(); return; }
    sending = Date.now();
    const button = event.submitter;
    if (button) setTimeout(() => {
      button.dataset.label = button.textContent;
      button.textContent = button.dataset.busy || 'Working';
      button.setAttribute('aria-busy', 'true');
    });
    // Still here: no answer came, and the form can go again.
    setTimeout(ready, 56000);
  });
  const ready = () => {
    sending = 0;
    for (const button of document.querySelectorAll('[aria-busy]')) {
      button.removeAttribute('aria-busy');
      button.textContent = button.dataset.label;
    }
  };
  addEventListener('pageshow', ready);

  // Catch me up: each part in turn, a sentence or so at a time, since a phone's
  // voice can stop for good in the middle of a long one.
  const listen = document.querySelector('#listen');
  if (listen && 'speechSynthesis' in window) {
    const parts = [...document.querySelectorAll('#rundown [data-say]')];
    const voice = window.speechSynthesis;
    let at = 0;
    let run = 0;
    // Not at the point in 1.5 or app.js.
    const pieces = (text) => text.match(/\S.*?(?:[.!?…]+(?=\s|$)|$)/g) || [];
    // The phone's usual voice, unless that one sends the words away.
    const mouth = (lang) => {
      const voices = voice.getVoices();
      const usual = voices.find((one) => one.default);
      return !usual || usual.localService ? null : voices.find((one) => one.localService && one.lang.startsWith(lang));
    };
    const mark = (part) => {
      for (const one of parts) one.classList.toggle('saying', one === part);
      if (part) part.scrollIntoView({ block: 'center', behavior: 'smooth' });
    };
    const stop = () => {
      run += 1;
      voice.cancel();
      mark(null);
      listen.textContent = at ? 'Go on' : 'Listen';
      listen.setAttribute('aria-pressed', 'false');
    };
    const say = (mine) => {
      if (mine !== run) return;
      if (at >= parts.length) { at = 0; stop(); listen.textContent = 'Listen again'; return; }
      const part = parts[at];
      mark(part);
      const words = pieces(part.dataset.say);
      words.forEach((text, n) => {
        const utterance = new SpeechSynthesisUtterance(text);
        utterance.lang = document.documentElement.lang || 'en';
        utterance.voice = mouth(utterance.lang) || null;
        if (n === words.length - 1) {
          const next = () => { if (mine === run) { at += 1; say(mine); } };
          utterance.onend = next;
          utterance.onerror = (event) => { if (event.error !== 'canceled' && event.error !== 'interrupted') next(); };
        }
        voice.speak(utterance);
      });
    };
    const start = () => {
      run += 1;
      voice.cancel();
      listen.textContent = 'Pause';
      listen.setAttribute('aria-pressed', 'true');
      say(run);
    };
    listen.hidden = false;
    listen.addEventListener('click', () => (listen.getAttribute('aria-pressed') === 'true' ? stop() : start()));
    // A tap on a part, but not on its link, reads from there.
    parts.forEach((part, n) => part.addEventListener('click', (event) => {
      if (event.target.closest('a')) return;
      at = n;
      start();
    }));
    addEventListener('pagehide', stop);
    // Chrome has no voices to tell of until it is first asked.
    voice.getVoices();
  }

  // The page refreshes in place: what you opened stays open, and nothing moves
  // while you write.
  const offline = (is) => {
    let note = document.querySelector('#offline');
    if (!is) { if (note) note.remove(); return; }
    if (note) return;
    note = document.createElement('p');
    note.id = 'offline';
    note.setAttribute('role', 'status');
    note.textContent = 'Can’t reach your computer. Trying again.';
    document.body.append(note);
  };
  const writing = () => [...document.querySelectorAll('textarea')].some((box) => box === document.activeElement || box.value !== box.defaultValue);
  const refresh = async () => {
    if (document.hidden || waiting() || writing()) return;
    const address = new URL(location.href);
    address.searchParams.delete('done');
    try {
      const response = await fetch(address, { signal: AbortSignal.timeout(12000) });
      if (response.status === 403) { location.reload(); return; }
      if (!response.ok) throw new Error(response.status);
      const fresh = new DOMParser().parseFromString(await response.text(), 'text/html');
      if (waiting() || writing()) return;
      const [old, main] = [document.querySelector('main'), fresh.querySelector('main')];
      // A new form has a new ID, which is no news.
      const same = (one) => one.outerHTML.replace(/value="[0-9a-f]{32}"/g, '');
      for (const part of main.querySelectorAll('details[data-key]')) {
        const before = [...old.querySelectorAll('details[data-key]')].find((one) => one.dataset.key === part.dataset.key);
        if (before) part.open = before.open;
      }
      if (same(old) !== same(main)) old.replaceWith(main);
      offline(false);
    } catch {
      offline(true);
    }
  };
  let timer;
  const again = () => {
    clearTimeout(timer);
    const seconds = Number(document.querySelector('main').dataset.poll);
    if (seconds) timer = setTimeout(async () => { await refresh(); again(); }, seconds * 1000);
  };
  document.addEventListener('visibilitychange', async () => {
    if (document.hidden || !document.querySelector('main[data-poll]')) return;
    await refresh();
    again();
  });
  again();
})();
