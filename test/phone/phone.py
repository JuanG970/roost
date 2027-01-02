#!/usr/bin/env python3
"""Roost's pages for a phone, used as you would, against the real thing.

An Emacs of its own, without your configuration, with its own home, Roost
state and tmux server, runs roost-phone and a stand-in agent
(demo_agent.py): real Git, tmux and host helper, no model calls. Each step
goes through the pages over HTTP, and with --chrome, pictures of them are
taken at a phone's size. The run exits 1 if a step fails.

    python3 test/phone/phone.py --out /tmp/phone --chrome google-chrome
    python3 test/phone/phone.py --keep      leave it running, to try it
"""
import argparse
import html
import http.client
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.parse
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
CHECKOUT = HERE.parent.parent


def lisp(value):
    return '"' + str(value).replace("\\", "\\\\").replace('"', '\\"') + '"'


class Phone:
    """What a phone does: opens pages and presses their buttons."""

    def __init__(self, port):
        self.port, self.cookie = port, None

    def request(self, method, path, form=None):
        """The answer's status, its Location or its text."""
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=70)
        headers = {"Cookie": self.cookie} if self.cookie else {}
        body = None
        if form is not None:
            body = urllib.parse.urlencode(form)
            headers.update({"Content-Type": "application/x-www-form-urlencoded",
                            "Origin": "http://127.0.0.1:%d" % self.port})
        connection.request(method, path, body, headers)
        answer = connection.getresponse()
        text = answer.read().decode()
        if answer.getheader("Set-Cookie"):
            self.cookie = answer.getheader("Set-Cookie").split(";")[0]
        connection.close()
        return answer.status, answer.getheader("Location") or text

    def page(self, path):
        status, text = self.request("GET", path)
        if status != 200:
            raise AssertionError("%s answered %s" % (path, status))
        return text

    def fields(self, text, action):
        """The hidden fields of the form on a page that posts to ACTION."""
        form = re.search(r'<form[^>]*action="%s"[^>]*>(.*?)</form>' % re.escape(action), text, re.S)
        if not form:
            raise AssertionError("No form for %s" % action)
        return {html.unescape(name): html.unescape(value) for name, value in
                re.findall(r'<input type="hidden" name="([^"]*)" value="([^"]*)">', form.group(1))}

    def press(self, path, action, **typed):
        """Open PATH, fill in its form for ACTION and send it; where it leads."""
        status, location = self.request("POST", action, {**self.fields(self.page(path), action), **typed})
        if status != 303:
            raise AssertionError("%s refused: %s" % (action, re.sub(r"<[^>]+>", " ", location)[-300:]))
        return location


class Run:
    def __init__(self, args):
        self.args = args
        self.work = Path(tempfile.mkdtemp(prefix="roost-phone-"))
        self.name = "roost-phone-" + uuid.uuid4().hex[:8]
        home = self.work / "home"
        (home / "code").mkdir(parents=True)
        self.env = dict(os.environ, HOME=str(home), GIT_CONFIG_NOSYSTEM="1", TMUX_TMPDIR=str(self.work),
                        GIT_CONFIG_GLOBAL=str(self.work / "gitconfig"), XDG_RUNTIME_DIR=str(self.work),
                        XDG_CONFIG_HOME=str(home / ".config"), LC_ALL="C.UTF-8")
        for name in ("TMUX", "TMUX_PANE", "EMACS_SOCKET_NAME"):
            self.env.pop(name, None)
        (self.work / "gitconfig").write_text("[user]\nname = Demo\nemail = demo@example.invalid\n")
        self.home, self.process, self.port = home, None, None

    def project(self, name, files):
        repo = self.home / "code" / name
        repo.mkdir()
        for path, text in files.items():
            (repo / path).write_text(text)
        for command in (["init", "-q", "-b", "main"], ["add", "-A"], ["commit", "-q", "-m", "Start"]):
            subprocess.run(["git", "-C", str(repo)] + command, check=True, env=self.env)

    def start(self):
        self.project("ledger", {"ledger.py": '"""A ledger."""\n', "README.md": "# ledger\n"})
        self.project("notes", {"notes.py": '"""Notes."""\n'})
        init = self.work / "init.el"
        init.write_text("""
(setq make-backup-files nil create-lockfiles nil server-name %(name)s server-socket-dir %(work)s)
(add-to-list 'load-path %(checkout)s)
(require 'server)
(require 'roost-phone)
(setq roost-state-directory %(state)s roost-socket-name %(name)s roost-notify nil roost-ready-worktrees nil
      roost-agent-commands '(("claude" %(python)s %(agent)s))
      roost-watch-interval 1 roost-watch-unfocused-interval 1
      roost-phone-port %(port)s roost-phone-token-file %(token)s)
(roost--remember-project "~/code/notes/")
(roost--remember-project "~/code/ledger/")
(server-start)
%(load)s
(roost-phone-mode 1)
(with-temp-file %(ready)s (insert (number-to-string (process-contact roost-phone--server :service))))
(while t (accept-process-output nil 1))
""" % dict(name=lisp(self.name), work=lisp(self.work), checkout=lisp(CHECKOUT), state=lisp(self.work / "state"),
           python=lisp(sys.executable), agent=lisp(HERE / "demo_agent.py"), token=lisp(self.work / "token"),
           port=self.args.port or "t",
           load="(load %s)" % lisp(self.args.load.resolve()) if self.args.load else "", ready=lisp(self.work / "ready")))
        self.log = open(self.work / "emacs.log", "w")
        self.process = subprocess.Popen([self.args.emacs, "-Q", "--batch", "-l", str(init)], env=self.env,
                                        stdout=self.log, stderr=subprocess.STDOUT, start_new_session=True)
        self.until("Emacs started", lambda: (self.work / "ready").exists() and (self.work / "ready").read_text())
        self.port = int((self.work / "ready").read_text())
        self.address = "http://127.0.0.1:%d" % self.port
        self.pairing = self.address + "/pair?t=" + (self.work / "token").read_text().strip()

    def until(self, what, check, seconds=60):
        """Wait for CHECK to hold, and give what it gave."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if self.process.poll() is not None:
                raise AssertionError("Emacs ended")
            held = check()
            if held:
                return held
            time.sleep(0.3)
        raise AssertionError("Not in %d s: %s" % (seconds, what))

    def finish(self):
        if self.process and self.process.poll() is None:
            os.killpg(self.process.pid, signal.SIGTERM)
            self.process.wait(10)
        subprocess.run(["tmux", "-L", self.name, "kill-server"], env=self.env, capture_output=True)
        shutil.rmtree(self.work, ignore_errors=True)


def text_of(page):
    return html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", page)))


def use(run, say):
    """Use the pages as you would; each step said as it passes."""
    phone = Phone(run.port)
    status, text = phone.request("GET", "/")
    assert status == 403 and "Not paired" in text
    status, location = phone.request("GET", run.pairing[len(run.address):])
    assert (status, location) == (303, "/")
    say("An unpaired phone sees nothing, and the link pairs it")

    assert "No tasks yet" in phone.page("/")
    tasks = {}
    for name, project, prompt in (("chart", "ledger", "Chart spending by category"),
                                  ("import", "ledger", "Find why the import drops rows"),
                                  ("release", "notes", "Tag and push the release"),
                                  ("budget", "ledger", "Add monthly budgets")):
        tasks[name] = phone.press("/new", "/new", project="~/code/" + project, agent="Claude",
                                  prompt=prompt).split("&done=")[0]
    say("Four tasks start from the phone, each in a worktree of its own")

    home = run.until("two agents ready, one asking, one at work",
                     lambda: (lambda page: page if page.count("Ready</span>") == 2 and "Asks you</span>" in page
                              and "Working</span>" in page else None)(phone.page("/")))
    said = text_of(home)
    assert said.index("Asks you") < said.index("Ready") < said.index("Working"), said
    say("The list says whose turn each is, what asks first")

    page = run.until("the reply is read", lambda: (lambda page: "largest first" in page and page)(phone.page(tasks["chart"])))
    assert "<b>largest first</b>" in page and "Chart spending by category" in page, text_of(page)
    run.until("the chart's file is listed", lambda: "chart.py" in phone.page(tasks["chart"]))
    say("A task's page has its reply, your prompt and its files")

    page = phone.page(tasks["release"])
    assert "git push origin v1.2" in page and "<textarea" not in page, text_of(page)
    status, text = phone.request("POST", "/send", dict(
        urllib.parse.parse_qsl(tasks["release"].split("?")[1]), text="yes", once="0" * 32))
    assert "asking you something" in text
    say("An agent's question is shown, and can't be answered by mistake")

    said = text_of(phone.page("/catch-up"))
    assert "3 agents wait for you. 1 is at work." in said and "1 offered task waits" in said, said
    say("Catch me up tells what waits")
    if run.args.chrome:
        pictures(run, tasks)
        say("The pages fit a phone, in the dark and in the light")
    if run.args.then:
        # An app of yours that shows these pages: its own checks, on this Emacs.
        subprocess.run(run.args.then, shell=True, check=True, timeout=300,
                       env=dict(run.env, EMACS_SOCKET_NAME=str(run.work / run.name), ROOST_PHONE_WORK=str(run.work),
                                ROOST_PHONE_TASKS=json.dumps(tasks)))
        say("The app that shows them too is content")

    form = phone.fields(phone.page(tasks["import"]), "/send")
    status, text = phone.request("POST", "/send", dict(form, text="Now fix the docs", turn="before"))
    assert status == 200 and "Now fix the docs</textarea>" in text, text_of(text)
    say("An answer to what the agent said before is shown again, not sent")
    for _ in range(2):  # Pressed twice: it goes once.
        status, location = phone.request("POST", "/send", dict(form, text="Now fix the docs"))
        assert status == 303, location
    run.until("the agent answered", lambda: "both number formats" in phone.page(tasks["import"]))
    log = subprocess.run(["tmux", "-L", run.name, "list-panes", "-a", "-F", "#{session_name} #{pane_id}"],
                         env=run.env, capture_output=True, text=True).stdout
    shown = "".join(subprocess.run(["tmux", "-L", run.name, "capture-pane", "-p", "-t", line.split()[1]],
                                   env=run.env, capture_output=True, text=True).stdout for line in log.splitlines())
    assert shown.count("The docs now show both") == 1, shown
    say("An answer reaches the agent, once however often it is sent")

    offer = re.search(r'href="(/new\?[^"]*offer=[^"]*)"', phone.page(tasks["import"]))
    started = phone.press(html.unescape(offer.group(1)), "/new", project="~/code/ledger", agent="Claude",
                          prompt="Warn about duplicate rows")
    run.until("the offer is gone", lambda: "It offers" not in phone.page(tasks["import"]))
    assert "duplicate" in phone.page(started)
    say("What an agent offers starts as a task, and waits no more")

    page = phone.page(tasks["chart"])
    phone.press(tasks["chart"], "/seen")
    page = phone.page("/")
    assert "chart-spending" in page.split("Everything else")[-1], text_of(page)
    say("One you marked as seen waits no more")
    errors = [line for line in (run.work / "emacs.log").read_text().splitlines()
              if re.search(r"^(Error|error in process|Roost phone:)", line)]
    assert not errors, errors
    say("Emacs reported no error")


def film(tasks):
    """The steps of docs/images/phone-demo.gif, which film.py makes of their pictures."""
    def tap(what):
        """A finger on WHAT, drawn where it would press."""
        return """(() => { const box = document.querySelector('%s').getBoundingClientRect(), dot = document.createElement('div');
                  Object.assign(dot.style, { position: 'fixed', zIndex: 9, width: '46px', height: '46px', borderRadius: '50%%',
                    background: 'rgb(255 255 255 / .45)', left: box.x + box.width / 2 - 23 + 'px', top: box.y + box.height / 2 - 23 + 'px' });
                  document.body.append(dot); })();""" % what
    def write(text):
        return """document.querySelector('textarea').value = '%s';
                  document.querySelector('form.answer button').scrollIntoView({ block: 'end' }); scrollBy(0, 24);""" % text
    def saying(n):
        return """{ const one = document.querySelectorAll('#rundown li')[%d]; one.classList.add('saying');
                  one.scrollIntoView({ block: 'center' }); document.querySelector('#listen').textContent = 'Pause'; }""" % n
    chart, send = tasks["chart"], "form.answer button"
    steps = [("/", "", 170), ("/", tap('a[href*="%s"]' % chart.split("id=")[1].split("&")[0]), 45), (chart, "", 230),
             (chart, write(""), 60), (chart, write("Show"), 20), (chart, write("Show refunds"), 20),
             (chart, write("Show refunds apart"), 80), (chart, write("Show refunds apart") + tap(send), 45),
             (chart, write("Show refunds apart") + "document.querySelector('%s').click();" % send, 170),
             ("/", tap('a[href="/catch-up"]'), 60), ("/catch-up", saying(0), 130), ("/catch-up", saying(1), 130),
             ("/catch-up", saying(2), 200)]
    return [dict(name="film-%02d-%d" % (n, time), path=path, run=script, **(dict(expect="Sent.") if ".click()" in script else {}))
            for n, (path, script, time) in enumerate(steps)]


def pictures(run, tasks):
    """Each page at a phone's size, in --out."""
    steps = [dict(name="agents", path="/"), dict(name="agents-light", path="/", scheme="light"),
             dict(name="task", path=tasks["chart"], whole=True), dict(name="task-top", path=tasks["chart"]),
             dict(name="asks", path=tasks["release"]), dict(name="offer", path=tasks["import"], whole=True),
             dict(name="catch-up", path="/catch-up",
                  run="document.querySelector('#rundown li:nth-child(3)').classList.add('saying')"),
             dict(name="catch-up-light", path="/catch-up", scheme="light"),
             dict(name="sent", path=tasks["chart"], expect="Sent.", run="""
                  document.querySelector('textarea').value = 'Show refunds apart';
                  document.querySelector('form.answer button').click()"""),
             dict(name="new", path="/new"), dict(name="new-light", path="/new", scheme="light")]
    if run.args.film:
        steps = film(tasks) + steps
    done = subprocess.run(["node", str(HERE / "shots.mjs"), run.args.chrome, run.address, run.pairing,
                           str(run.args.out)], input=json.dumps(steps), text=True, capture_output=True, timeout=180)
    print(done.stdout, done.stderr[-2000:], sep="", flush=True)
    assert done.returncode == 0, "Something on a page is wrong: see PROBLEM above"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--emacs", default="emacs")
    parser.add_argument("--chrome", help="A Chrome, for pictures of the pages")
    parser.add_argument("--out", type=Path, default=Path("phone-shots"), help="Where the pictures go")
    parser.add_argument("--film", action="store_true", help="Also take the pictures that film.py makes a GIF of")
    parser.add_argument("--port", type=int, help="The port to serve on, instead of a free one")
    parser.add_argument("--load", type=Path, help="Lisp to load into that Emacs, for an app that shows these pages")
    parser.add_argument("--then", help="A shell command to run while the four tasks are there")
    parser.add_argument("--keep", action="store_true", help="Leave it running until you press C-c")
    args = parser.parse_args()
    if args.chrome:
        args.out.mkdir(parents=True, exist_ok=True)
    run = Run(args)
    try:
        run.start()
        use(run, lambda what: print("ok    " + what, flush=True))
        if args.keep:
            print("Open %s in a browser on this machine; C-c ends it." % run.pairing, flush=True)
            run.process.wait()
    except KeyboardInterrupt:
        pass
    except (AssertionError, AttributeError, IndexError, OSError, subprocess.SubprocessError) as problem:
        print("FAIL  %s: %s" % (type(problem).__name__, problem), flush=True)
        print((run.work / "emacs.log").read_text()[-4000:])
        sys.exit(1)
    finally:
        run.finish()


if __name__ == "__main__":
    main()
