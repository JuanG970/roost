# This fork and the original

[csheaff/roost](https://github.com/csheaff/roost) is the original, and the source
of nearly everything here. This fork adds what its owner needs daily, and takes
in the original's changes as they land. Both are under the
[GNU GPL, version 3 or later](../LICENSE); each commit keeps its author.

## What is different

| Change | Where | Since |
| --- | --- | --- |
| [Roost on your phone](phone.md) | `roost-phone.el`, `phone/`, `test/phone/`, all new files | Jan 2027 |
| An Org entry gives a task its branches, agent and prompt | `roost.el` | Dec 2026 |
| Claude's model and effort in the new task draft | `roost.el`, `scripts/roost_remote.py` | Dec 2026 |
| Other frames are left alone while a minibuffer is open | `roost.el` | Dec 2026 |
| An `env` in front of an agent's command is followed in search, `V` and the setup check | `roost.el`, `scripts/roost_remote.py` | Dec 2026 |
| The note box opens in a window under pgtk | `roost.el` | Dec 2026 |
| Roost compiles on an Emacs without a window system | `roost.el` | Dec 2026 |
| Install steps, security notes and this page name the fork | `README.md`, `docs/`, `SECURITY.md` | Jan 2027 |

None of these has been offered to the original yet.

## How far apart they are

The fork has everything the original had up to
[`6e47146`](https://github.com/csheaff/roost/commit/6e47146) of January 1, 2027.
To see how it stands now:

```sh
git remote add upstream https://github.com/csheaff/roost
git fetch upstream
git log --oneline main..upstream/main     # what the fork lacks
git log --oneline --no-merges upstream/main..main   # what it adds
```

## How they are kept together

- The original comes in as a plain merge, never a rebase, in a pull request of its
  own whose checks must pass: `git merge upstream/main`.
- What the fork adds goes in files of its own where it can, as the phone pages do,
  so that merges stay quiet.
- The original's rules hold here too, above all that Roost never answers an agent's
  permission prompt and never changes global agent settings.
