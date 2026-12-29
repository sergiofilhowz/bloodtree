# bloodtree

Git worktrees that share blood with your main folder.

`git worktree add` writes every file again and leaves out what git ignores, so each worktree costs a full checkout, then an install, then a
build. A bloodtree is an ordinary git worktree made of copy-on-write clones: it is born with `node_modules`, `target` and `.env` already in
it, and it only spends disk on what changes.

```
new    <name> [base]   grow a worktree
overlay [seed]         mount a build cache, on Linux
unmount                detach that build cache
list                   every branch on this trunk
status                 what changed in this one
rm     <name>          cut it off, the git branch stays
adopt                  turn a plain worktree into one
sync   <from> <to>     mirror a folder without copying it
setup                  hook into git and your agents
```

## Install

```sh
curl -fsSL https://sergiofilhowz.github.io/bloodtree/install.sh | sh
bloodtree setup
```

The installer downloads one file from the latest release, checks its SHA-256 and puts it in `~/.local/bin`.

| | shares blocks on | proven by |
|---|---|---|
| macOS 15+, Apple Silicon | APFS | `test.sh` |
| Linux, x86-64 | Btrfs, XFS with reflink | `smoke-linux.sh`, in Docker: Btrfs shares, ext4 doesn't and takes overlays |
| Windows, x86-64 | ReFS, Dev Drive (Windows 11 24H2) | `smoke-windows.sh`, on Windows Server 2025: ReFS shares, NTFS doesn't |

`new` and `adopt` first try to share a file between the actual source and destination.
If that fails on Linux, they use the repository's frozen build directory when configured.
Without one, `new` refuses and the automatic hook leaves plain worktrees alone.
`sync` still copies and says so when it cannot share blocks.

## Linux build overlays on ext4

Set `bloodtree.overlaySeed` once in the local Git config. Git checks out the source files normally.
Bloodtree mounts the build directory separately with `fuse-overlayfs`. Each worktree sees the same
initial files and writes to a private layer. Editing an existing file can copy its full contents.
Ignored files such as `.env` stay in the main checkout, and `new` names them on standard error. This mode needs Linux, access to `/dev/fuse`,
`fuse-overlayfs`, `fusermount3` and GNU coreutils on PATH, and a writable parent for the seed. No setup hook is needed.
On Ubuntu, AppArmor may let `fusermount3` mount only in your home, `/mnt`, `/media` and `/tmp`: keep the seed in one of them.

Start with a **trusted, dedicated seed outside the checkouts**. Keep it unchanged for the lifetime
of all its overlays, even while unmounted. Never use the output directory of a running build.
Use a new seed for a new toolchain or profile. Tools that write through absolute paths or symlinks
can still write outside the overlay. As without an overlay, `new` refuses a tracked link into the main checkout.

For a Cargo project, prepare the seed once from the main checkout. Use the same build flags in both
worktrees. A relative `bloodtree.overlaySeed` starts at the main checkout, and a seed
given to a command at the current folder.

```sh
set -eu
seed=$(mktemp -d "$HOME/build-seed.XXXXXXXX")
CARGO_BUILD_BUILD_DIR="$seed" cargo build --release --locked
git config --local bloodtree.overlaySeed "$seed"
```

Then run `bloodtree new experiment`. When it mounts an overlay, the terminal shows the Cargo
command with the correct build directory. Bloodtree leaves your shell and Cargo configuration
alone. In a script on ext4, capture the paths explicitly.

```sh
set -eu
tree=$(bloodtree new experiment)
cd "$tree"
build=$(bloodtree overlay)
CARGO_BUILD_BUILD_DIR="$build" cargo build --release --locked
```

Keep final Cargo targets separate per checkout. Run `bloodtree adopt` in an existing linked
worktree. The first overlay of an existing checkout gives its files new dates, in the same order, also
to the ones that git ignores. Otherwise Cargo, which compares dates, can take an older checkout for
already built. Tracked hard links prevent adoption because changing their dates would affect other files.
After a reboot or
`bloodtree unmount`, `adopt` reopens the original layer, even if the default seed has changed.
`bloodtree overlay` also reopens it and prints the path. Both also remount it if `fuse-overlayfs`
was killed. While unmounted, the build path is read-only, so a build that uses it stops at once.
For a one-off override use `bloodtree new experiment --overlay "$seed"`. Remove the default with
`git config --local --unset bloodtree.overlaySeed`. A mount remains active until unmounted.
Use the returned directory only for disposable build files. Keep `bloodtree.dir` outside the seed.
Since an overlay brings no ignored files into the checkout, `rm` treats ignored folders there as local work
even when the main checkout has a folder with the same name. The private layer lives in a
`.bloodtree-*` directory alongside the seed. The worktree's Git administrative directory
holds the link to it. The sizes in `bloodtree list` cover only the checkout.

Stop builds and use `bloodtree rm experiment` from the main checkout to unmount the view,
remove the worktree and discard its private cache. Save any other worktree changes first.
Even `--force` refuses a busy mount. It discards files written to an unmounted view, and it cuts
the worktree when its private layer is missing. Direct `git worktree remove` bypasses overlay cleanup.
Run `./smoke-overlay.sh "$PWD/bloodtree"` with `TMPDIR` set to test the mount lifecycle.

## With git and your agents

`bloodtree setup` makes every worktree a bloodtree, whoever creates it:

| | how |
|---|---|
| `git worktree add`, Claude Code | a `post-checkout` hook in your global git settings, which needs git 2.54 |
| Codex | a `SessionStart` hook in `~/.codex/hooks.json`; Codex asks you to trust it: run `/hooks` in it |
| Antigravity | a `SessionStart` hook in `~/.gemini/config/hooks.json` |
| Pi | an extension in `~/.pi/agent/extensions` |

It also gives them a short skill, in `~/.agents/skills` and `~/.claude/skills`. What was in those files stays as it was, a file it can't
read is refused by name, and `bloodtree setup --undo` takes out only what it put in. An app that brings an older git of its own doesn't run
the git hook: there, `bloodtree adopt` inside the worktree does the same.

For scripts, without a terminal: `new` prints only the path (what an overlay lacks goes to standard error), `list` prints name, branch, changed files, bytes and state (`locked`, `gone`)
split by tabs, and `status` prints what `git status --porcelain` does, with ` = file` for the touched ones.

## How it works

With reflinks each file is a clone of the main folder's: both use the same blocks on the disk, and the system splits a file where it is first written.
`new` clones what the main folder has and lets git rewrite only what differs from the base commit, so uncommitted changes don't come along.
Writing in a worktree never changes the main folder: the tests try 27 ways to do it and compare every file, date and permission after each.

- Worktrees go to `../<repository>.trees/<name>`. `git config bloodtree.dir <folder>` picks another place, relative to the main folder.
- With reflinks, what git ignores comes along, except what `bloodtree.skip` names: see [What stays behind](#what-stays-behind).
- Some folders remember their old path and are left behind: Python environments (`pyvenv.cfg`), CMake builds (`CMakeCache.txt`) and SwiftPM's
  `.build`. So is an ignored folder with a link into the main folder. A tracked link like that makes `new` refuse.
- With reflinks, `adopt` replaces only files that hold the same bytes as the main folder's. [Build overlays](#linux-build-overlays-on-ext4) preserve file contents and refresh dates.
- `rm` refuses when something would be lost: changes, commits that are nowhere else, ignored files that are only there. `--force` cuts anyway.
- `sync` only deletes inside folders it made. `--keep <name or *.ext>` leaves alone what the target already has by that name.
- A program that writes to the main folder by its absolute path still changes it.

### What stays behind

A build cache is good to have twice. A dev database with writes still to send is not: both copies would send them. Name it before `new`:

```sh
git config --add bloodtree.skip '.data/outbox.db*'
```

- A rule is a line of `.gitignore` that starts at the top of the repository: a file, a folder or a `*`, also inside an ignored folder, whose
  other files still come along. `**/*.sqlite` looks at any depth. The `*` above takes SQLite's `-wal` and `-shm` too.
- `new` and `adopt` say so when a rule matches nothing. The hooks have nobody to tell, so try a new rule with `new` first.
- It doesn't take out what a worktree already has, nor what git tracks, and it doesn't look inside another repository: name its whole folder.
- `rm` refuses to lose what a worktree made for itself in that place.

### The numbers

A file counts as new when its size or its date is not the main folder's. A big file edited in place still shares most of its blocks, so the
real cost can only be lower than what `list` says. `Looks like` and `Costs` both add up the worktrees, without the main folder. `du` and
Finder show the full size of every clone, so only the free space of the disk confirms it. A file deleted from the main folder gives its
space back when no worktree uses it any more.

### Touched

git compares contents, so a file edited and then undone by hand leaves `git status`. `bloodtree status` still shows it, until git writes it
again (`restore`, `checkout`, `reset --hard`) or a commit takes it. For that, `new` sets hooks in the worktree alone, through
`extensions.worktreeConfig`. They need git 2.54, and keep the path of the program: if it moves, those worktrees stop clearing the mark.
Dates are compared in seconds, so an edit in the same second git wrote may escape. Not on Windows.

## Building

Written in [Blood](https://github.com/anomalyco/blood) 0.0.23. `./test.sh` compiles and tests; `./dist.sh` makes the three programs from a
Mac, with [Zig](https://ziglang.org/download) 0.17.1 in `$ZIG` or in the PATH. Blood 0.0.23 can't make one for Intel Macs.

Every push here is compiled and proven on the three systems; a tag `v*` also makes the release. The page is `site/`, published from `main`.

Pull requests are welcome. CI doesn't start by itself on one from a fork: the maintainer starts it after reading the change. Run `./test.sh`
on a Mac, or the smoke test of your system, and say in the pull request which one passed.

MIT
