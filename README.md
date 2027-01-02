# Roost

[![CI](https://github.com/JuanG970/roost/actions/workflows/ci.yml/badge.svg)](https://github.com/JuanG970/roost/actions/workflows/ci.yml)
[![Phone](https://github.com/JuanG970/roost/actions/workflows/phone.yml/badge.svg)](https://github.com/JuanG970/roost/actions/workflows/phone.yml)

*A fork of [csheaff/roost](https://github.com/csheaff/roost), whose author made
nearly all of what you see here. [What this fork adds](#what-this-fork-adds).*

**Run coding agents side by side in Emacs.** Give each task its own Git branch,
worktree and tmux terminal, locally or over SSH. The sidebar shows who needs
you. Answer in the agent’s own terminal and review the changes in Magit.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workspace-bezel-dark.png">
  <img src="docs/images/workspace-bezel-light.png" alt="Roost with Bezel. The spending-chart task is selected beside a Ghostel chart and a brief asking whether to subtract refunds or show them separately.">
</picture>

*Illustrative GNU Emacs workspace with optional [Bezel](https://github.com/csheaff/emacs-bezel) styling.
`notes` is on the sample SSH host `dev`. `ledger` and `trails` are local.
[See the same task without Bezel](#roost-without-bezel).*

## What this fork adds

<img align="right" width="230" src="docs/images/phone-demo.gif" alt="Roost on a phone. A tap on a task opens what its agent said, “Show refunds apart” is typed and sent, and Catch me up reads aloud what waits.">

- **[Roost on your phone](docs/phone.md).** See which agents wait for you, read
  what they said, answer them, start new ones, or have it all read aloud while
  you walk. It is plain Emacs Lisp with no package to install, and your own
  computer serves it. Try it in a browser with stand-in agents:
  `make phone-try PHONE_FLAGS=--keep`.
- **Model and effort in the draft.** Choose Claude's model and effort for one
  task as you write its prompt.
- **More from Org.** An Org entry can give a task its branches, agent and prompt.
- **Two accounts of one agent.** An `env` in front of an agent's command is
  followed in search, the conversation view and the setup check.
- **Fixes:** the note box keeps the keyboard on Wayland (pgtk), other frames stay
  still while you type in the minibuffer, and Roost compiles on an Emacs without
  a window system.

[How far the fork is from the original](docs/fork.md) lists every change, and how
the two are kept together. For Roost without these, use the original.

<br clear="right">

## One task, start to finish

1. **Start.** Press `C-c r c` in a Git project. Write a prompt or start from a
   region, Org heading or issue. `C-c C-c` sends the [draft](docs/images/roost-new-task.png).
2. **Switch.** `C-c r n` takes you to the next agent waiting for you.
   Agents keep working when you close Emacs.
3. **Catch up.** Check the [optional brief](#the-task-panel) in the right panel.
   Press `a` there for decisions or `C-c r V` for the [conversation](docs/images/roost-read.png).
4. **Review.** Click a changed file for its [diff](docs/images/roost-review.png).
   Mark a line with `;` and send your review with `@`.
5. **Finish.** `C-c r P` opens a pull request. `C-c r m` merges locally
   and retires the task.

See the [dashboard](docs/demo.md#roost-with-and-without-bezel) or watch an agent
[build an interactive page](docs/images/roost-show-page.gif).

## The task panel

The agent can add a [five-line brief](docs/manual.md#where-it-stands) to each
reply. The panel keeps the latest one in view. It’s off by default. To try it,
set `(setopt roost-agent-brief t)` after loading Roost and start a new task.

To understand a change, choose **Walkthrough…** there and add a question. The
agent can show an example you can change beside its terminal. Set up
[agent pages](docs/manual.md#walkthroughs) first.

## Get started

Use Emacs 29.1+, [Ghostel](https://github.com/dakra/ghostel) 0.68.0+ and
[ghostel-tmux](https://github.com/dakra/ghostel-tmux) 0.4.0+. Each host needs
Git, tmux 3.1+, Python 3.9+ and a signed-in agent CLI. Roost supports
[Claude Code](https://claude.com/claude-code), [Codex](https://github.com/openai/codex),
[Pi](https://github.com/earendil-works/pi) and [OpenCode](https://opencode.ai).

In Emacs 30 with MELPA configured, add this to your init file.

```elisp
(use-package ghostel :ensure t)

(use-package ghostel-tmux
  :vc (:url "https://github.com/dakra/ghostel-tmux" :rev :newest))

(use-package roost
  :vc (:url "https://github.com/JuanG970/roost" :rev :newest)
  :demand t
  :bind ("C-c r" . roost-dispatch)
  :config
  (roost-watch-mode 1)
  (roost-sidebar-mode 1))
```

Run `M-x roost-doctor` to check your setup. Press `C-c r` for the menu.
The [install guide](docs/manual.md#install) covers Emacs 29, straight.el,
Doom and Evil. See [configuration](docs/manual.md#configuration) for SSH hosts.

You decide what to stage and commit. Roost leaves global agent settings
alone. See [how it works](docs/manual.md#how-it-works) and [what runs where](docs/manual.md#security).

## Roost without Bezel

The same task with standard Emacs styling. [Compare the workspace,
dashboard and task panel side by side](docs/demo.md#roost-with-and-without-bezel).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workspace-plain-dark.png">
  <img src="docs/images/workspace-plain-light.png" alt="Roost without Bezel. The same local and remote projects, spending chart, refund question and pull request checks.">
</picture>

[Manual](docs/manual.md) · [Phone](docs/phone.md) · [Screenshots and demos](docs/demo.md) ·
[Changes](CHANGELOG.md) · [Roadmap](docs/roadmap.md) ·
[Orca comparison](docs/orca-comparison.md) · GPL-3.0-or-later, as the original
