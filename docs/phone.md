# Roost on your phone

Your agents, on your phone, while your computer works on. See whose turn each
one is, read what it said, answer it, start a new task, or have it all read
aloud as you walk. It is this fork's own addition; the original Roost leaves
phones to Claude Code's Remote Control.

| Agents | A task | Catch me up | New task |
| --- | --- | --- | --- |
| ![The list of agents, with those that wait for you first](images/phone-agents.png) | ![What one agent said, with a table and its files](images/phone-task.png) | ![The rundown, as the phone reads it aloud](images/phone-catch-up.png) | ![The form for a new task](images/phone-new.png) |

*Made by `make phone-try` with stand-in agents: real Git, tmux and host helper,
no model calls.*

## Try it on your computer

It needs no phone, no agent and nothing but Emacs, Git, tmux and Python:

```sh
git clone https://github.com/JuanG970/roost && cd roost
make phone-try PHONE_FLAGS=--keep
```

It uses the pages as you would, says each step as it passes, then prints an
address to open in a browser here. `C-c` ends it and removes what it made. Your
own tasks, settings and agents are not touched.

## Put it on your phone

The pages come from your Emacs, on this machine alone (`127.0.0.1`). Something
has to carry them to your phone over https. [Tailscale](https://tailscale.com)
does, and only to your own devices:

1. On your computer, run `tailscale serve --bg --https=8445 7337`. It prints the
   address, such as `https://laptop.example.ts.net:8445`.
2. In your init file:

   ```elisp
   (setopt roost-phone-address "https://laptop.example.ts.net:8445")
   (require 'roost-phone)
   (roost-phone-mode 1)
   ```

3. Run `M-x roost-phone` and open the link it shows on your phone, once. Then
   add the page to your Home Screen. If the app there says it is not paired,
   paste the same link into it.

Don't use `tailscale funnel` or open the port in a router: the pages start
agents that run as you.

To unpair every phone, delete `roost-phone-token-file` and turn
`roost-phone-mode` off and on.

## What is on it

- **Agents** lists every task: what waits for you first, one that asks before
  one that is done, then what is at work, then the rest.
- **A task** has what the agent said (its first 2,000 characters), its brief when `roost-agent-brief` is on,
  what you asked, the files it changed and what it offers. Write in the box to
  answer it. *Mark as seen* takes it off what waits for you.
- **Catch me up** tells what waits for you, a few sentences each. *Listen* has
  the phone read it aloud, from the part you tap, in a voice kept on the phone
  where it has one. Keep the screen on: a phone can stop a page's voice when it
  locks.
- **New task** starts an agent in any project Roost knows, in a worktree and
  branch of its own. An offer starts the same way, from the page of the task that
  made it.

## What it won't do

- **Answer an agent's question.** An agent that asks for permission shows what it
  asks, and no box: a reply could be taken for a yes. Answer it in its terminal
  or, for Claude Code, in the Claude app.
- **Merge, retire or discard.** Look at the change from Emacs first.
- **Send twice.** Each form carries its own ID, so a second tap, or one after the
  connection dropped, sends nothing new. What did not go comes back with your
  words still in the box.
- **Answer what you have not read.** If the agent went on after you opened its
  page, you see what it says now, and choose whether your answer still goes. It
  goes by what Emacs last heard, which can be some seconds old.
- **Load anything from elsewhere.** The pages hold no outside script, font or
  picture, and a page may run only the app's own script.

## Who can reach it

- It listens on `127.0.0.1` only, and only while `roost-phone-mode` is on.
- Every page but the app's own style, script and icon needs the cookie that the
  pairing link leaves on your phone. It holds a random 256-bit token, which the
  link carries, so treat the link as a password. The token is kept in
  `roost-phone-token-file`, readable by you alone.
- A browser gives a cookie to every port of the same name. So whatever else you
  serve at `laptop.example.ts.net`, on any port, is sent the token by a paired
  phone: serve only programs you trust there. The same goes for other servers on
  `127.0.0.1` while a browser on this computer is paired, which lasts until you
  close it.
- A button pressed on another site's page is refused, and no other site can show
  these pages in a frame.
- What an agent wrote is shown as text. It can't become part of a page.
- Whoever holds the phone can start agents and talk to them, as you can. Lock it,
  and unpair it if you lose it.

## Settings

| Setting | What it does |
| --- | --- |
| `roost-phone-port` | The port on this machine; 7337 |
| `roost-phone-address` | Where your phone reaches it, for the pairing link |
| `roost-phone-token-file` | Where the token is kept |
| `roost-phone-agents` | The agents a new task can have, by the names you want to see; those of `roost-agent-commands` when nil |

## In an app of your own

If you already have a page on your phone, it can show these: `roost-phone-respond`
takes a method, a path and the form, and gives the page's title and HTML. Set
`roost-phone-base` to where your app keeps them, `roost-phone-links-function` to
add links to a task, and `roost-phone-refusal-function` to say why a new task
can't start. Who may ask is then yours to check. `test/phone/phone.py` takes
`--load` and `--then`, to run your app's own checks on the same stand-in agents.
