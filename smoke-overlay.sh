#!/bin/sh
# Linux, as an ordinary user with /dev/fuse, fuse-overlayfs and fusermount3.
# Run with the absolute path of the binary. Use only the temporary repo below.
set -eu
bt=${1:?usage: smoke-overlay.sh /absolute/path/to/bloodtree}
root=$(mktemp -d "${TMPDIR:?}/bloodtree-overlay.XXXXXXXX")
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
cleanup() {
    cd /
    # Lazily: a view whose fuse-overlayfs is dead can't be unmounted in any other way.
    for view in "$root"/*/.bloodtree-*/view "$root"/.bloodtree-*/view; do
        fusermount3 -uz "$view" 2>/dev/null || true
    done
    if grep -F "$root" /proc/self/mountinfo; then return 1; fi
    chmod -R u+rwX "$root"
    rm -rf "$root"
}
trap cleanup EXIT
reject() {
    if "$@" >"$root/out" 2>&1; then echo "unexpected success: $*"; exit 1; fi
}
mkdir "$root/fail"
printf '#!/bin/sh\nexit 1\n' > "$root/fail/fuse-overlayfs"
chmod +x "$root/fail/fuse-overlayfs"
cd "$root"
mkdir 'frozen build' other
seed="$root/frozen build"
echo original > "$seed/object"
echo old > "$seed/obsolete"
git init -q -b main repo
cd repo
git config user.email test@example.invalid
git config user.name test
echo first > tracked
echo .env > .gitignore
git add tracked .gitignore
git commit -qm first
echo second > tracked
git commit -qam second
echo dirty > tracked
echo ignored > .env
reject "$bt" overlay "$seed"
reject "$bt" new invalid --overlay "$root/absent"
test ! -e "$root/repo.trees/invalid"
reject git rev-parse --verify refs/heads/invalid
mkdir "$root/bad,option"
reject "$bt" new bad --overlay "$root/bad,option"
test ! -e "$root/repo.trees/bad"
reject env PATH="$root/fail:$PATH" "$bt" new failed --overlay "$seed"
reject git rev-parse --verify refs/heads/failed
test ! -e "$root/repo.trees/failed"
test -z "$(find "$root" -name '.bloodtree-*' -print)"
echo "ok: invalid seeds roll back the worktree and branch"

mkdir target
git config --local bloodtree.overlaySeed target
reject "$bt" new live
reject git rev-parse --verify refs/heads/live
test ! -e "$root/repo.trees/live"
rmdir target
git config --local bloodtree.overlaySeed .
reject "$bt" new root-seed
reject git rev-parse --verify refs/heads/root-seed
test ! -e "$root/repo.trees/root-seed"
test "$(cat .env)" = ignored
git worktree add -q -b sibling ../sibling
reject "$bt" new sibling-seed --overlay "$root/sibling"
reject git rev-parse --verify refs/heads/sibling-seed
git worktree remove ../sibling
test -z "$(find "$root" -name '.bloodtree-*' -print)"
git config --local bloodtree.overlaySeed '../frozen build'
ln -s "$seed" "$root/alias"
git config --local bloodtree.dir '../alias/nested/trees'
reject "$bt" new into-seed
grep -q 'outside the frozen build' "$root/out"
test ! -e "$seed/nested"
git config --local --unset bloodtree.dir
rm "$root/alias"
echo "ok: the worktree destination never writes into the frozen build"
reject env PATH="$root/fail:$PATH" "$bt" new auto-failure
reject git rev-parse --verify refs/heads/auto-failure
test ! -e "$root/repo.trees/auto-failure"
one=$("$bt" new one HEAD~1)
mountpoint -q "$(cat "$(git -C "$one" rev-parse --absolute-git-dir)/bloodtree.overlay")/view"
git config --local bloodtree.overlaySeed "$root/other"
two=$("$bt" new two --overlay "$seed")
test "$(cat "$one/tracked")" = first
test "$(cat "$two/tracked")" = second
test ! -e "$one/.env"
test ! -e "$two/.env"
cd "$one"
a=$("$bt" overlay)
test "$a" = "$("$bt" overlay "$seed")"
reject "$bt" overlay "$root/other"
echo private > "$a/object"
rm "$a/obsolete"
echo new > "$a/new"
cd "$two"
b=$("$bt" overlay)
test "$a" != "$b"
test "$(cat "$b/object")" = original
test "$(cat "$b/obsolete")" = old
test ! -e "$b/new"
echo "ok: independent worktrees, changes and whiteouts"

cd "$one"
"$bt" unmount
test ! -e "$a/object"
"$bt" adopt
mountpoint -q "$a"
test "$("$bt" overlay)" = "$a"
test "$(cat "$a/object")" = private
test ! -e "$a/obsolete"
echo dirty > tracked
cd "$root/repo"
reject "$bt" rm one
test "$(cat "$a/new")" = new
# A live file descriptor must block even a forced removal.
exec 8< "$a/object"
reject "$bt" rm one --force
exec 8<&-
test -f "$one/tracked"
test "$(cat "$a/new")" = new
# Refuse a different mount at the same path or a redirected worktree record.
slot=${a%/view}
mv "$slot/mount" "$root/mount-id"
echo wrong > "$slot/mount"
reject "$bt" rm one --force
mv "$root/mount-id" "$slot/mount"
admin=$(git -C "$one" rev-parse --absolute-git-dir)
printf '%s' "${b%/view}" > "$admin/bloodtree.overlay"
reject "$bt" rm one --force
printf '%s' "$slot" > "$admin/bloodtree.overlay"
test "$(cat "$b/object")" = original
cd "$one"
"$bt" unmount
git restore tracked
# A build with the old path must fail at once and not start from zero in the bare folder.
# shellcheck disable=SC2016
reject sh -c 'echo unsaved > "$1/offline"' sh "$a"
chmod u+w "$a"
echo unsaved > "$a/offline"
reject "$bt" overlay
cd "$root/repo"
reject "$bt" rm one
grep -q 'files written while unmounted' "$root/out"
test "$(cat "$a/offline")" = unsaved
"$bt" rm one --force
test ! -e "${a%/view}"
"$bt" rm two
test ! -e "${b%/view}"
test "$(cat "$seed/object")" = original
test "$(cat "$seed/obsolete")" = old
echo "ok: remount, busy removal, offline files and cleanup"

git worktree add -q -b existing ../existing
cd ../existing
reject "$bt" overlay
git config --local bloodtree.overlaySeed "$seed"
echo local >tracked
"$bt" adopt --hook
test "$(cat tracked)" = local
git restore tracked
view=$("$bt" overlay)
test "$(cat "$view/object")" = original
"$bt" unmount
mv "$seed" "$root/replaced"
mkdir "$seed"
reject "$bt" overlay
cd "$root/repo"
"$bt" rm existing
test ! -e "${view%/view}"
test "$(git worktree list | wc -l)" -eq 1
echo "ok: attach to existing worktrees, refuse a replaced base"

git config --local --unset bloodtree.overlaySeed
reject "$bt" new without-seed
grep -q 'bloodtree.overlaySeed' "$root/out"
test ! -e "$root/repo.trees/without-seed"
echo "ok: automatic overlays, explicit overrides and no implicit live base"

# From here on, each case has a repository of its own.
fresh() {
    here="$root/$1"
    mkdir -p "$here/seed"
    cd "$here"
    echo original > seed/object
    git init -q -b main repo
    cd repo
    git config user.email test@example.invalid
    git config user.name test
    echo one > file
    git add file
    git commit -qm one
    git config --local bloodtree.overlaySeed ../seed
}
slot_of() { cat "$(git -C "$1" rev-parse --absolute-git-dir)/bloodtree.overlay"; }
no_slots() { test -z "$(find "$here" -maxdepth 2 -name '.bloodtree-*' -print)"; }

old_checkout() {
    fresh old_checkout
    echo outside > ../outside
    ln -s ../outside link
    echo gen/ > .gitignore
    git add link .gitignore
    git commit -qm link
    git worktree add -q -b old ../old
    cd ../old
    echo mine > untracked
    mkdir gen
    echo source > gen/source
    echo built > gen/built
    ln ../outside gen/store
    touch -d 2001-01-01 file untracked gen/source ../outside
    touch -d 2002-01-01 gen/built
    touch -d 2010-01-01 ../seed/object
    "$bt" adopt
    # A build tool compares dates: everything here must be newer than what the seed was built from.
    env test file -nt ../seed/object
    env test untracked -nt ../seed/object
    env test gen/source -nt ../seed/object
    # In the same order, or make would take an old build of this worktree for a new one. Not the shell's test, which may skip ns.
    env test gen/built -nt gen/source
    test ! ../outside -nt ../seed/object
    test "$(git status --porcelain)" = '?? untracked'
    # Only the first time: the private layer already belongs to these files.
    touch -d 2001-01-01 file
    "$bt" unmount
    "$bt" adopt
    test ! file -nt ../seed/object
    echo "ok: a checkout older than the seed is not taken for built"
}

hard_link() {
    fresh hard_link
    git worktree add -q -b old ../old
    cd ../old
    echo keep > .bloodtree-adopt
    ln -f ../repo/file file
    touch -d 2001-01-01 ../repo/file
    before=$(stat -c %y ../repo/file)
    reject "$bt" adopt
    grep -q 'tracked hard link' "$root/out"
    test "$(stat -c %y ../repo/file)" = "$before"
    test "$(cat .bloodtree-adopt)" = keep
    rm .bloodtree-adopt
    test ! -e "$(git rev-parse --absolute-git-dir)/bloodtree.overlay"
    no_slots
    echo "ok: adopt leaves a tracked hard link and the probe name alone"
}

stopped() {
    # Killed while it gives the checkout new dates, which starts by asking git for the files.
    fresh stopped
    git worktree add -q -b old ../old
    cd ../old
    touch -d 2001-01-01 file
    touch -d 2010-01-01 ../seed/object
    mkdir "$here/kill"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\ncase "$*" in *ls-files*--recurse-submodules*) kill -9 $PPID; exit 1 ;; esac\nexec %s "$@"\n' "$(command -v git)" > "$here/kill/git"
    chmod +x "$here/kill/git"
    reject env PATH="$here/kill:$PATH" "$bt" adopt
    test ! file -nt ../seed/object
    "$bt" adopt
    env test file -nt ../seed/object
    echo "ok: an adoption that was killed is finished by the next one"
}

no_mount() {
    fresh no_mount
    git worktree add -q -b old ../old
    cd ../old
    touch -d 2001-01-01 file
    touch -d 2010-01-01 ../seed/object
    env PATH="$root/fail:$PATH" "$bt" adopt --hook </dev/null
    test ! file -nt ../seed/object
    no_slots
    echo "ok: a hook that can't mount changes nothing"
}

submodule() {
    fresh submodule
    git init -q -b main ../lib
    git -C ../lib -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m lib
    git -c protocol.file.allow=always submodule --quiet add "$here/lib" lib
    git commit -qm lib
    git config submodule.recurse true
    one=$("$bt" new one)
    test -f "$one/file"
    echo "ok: new with submodule.recurse"
}

touch_marks() {
    fresh touch_marks
    echo two > second
    git add second
    git commit -qm two
    one=$("$bt" new one)
    test -z "$(cd "$one" && "$bt" status)"
    # A bloodtree that gets its first overlay later, as on a disk that shares blocks.
    cd "$one"
    sleep 1.1 # git compares whole seconds
    echo edited > file
    echo one > file
    test "$("$bt" status)" = ' = file'
    git restore file
    "$bt" unmount
    rm -r "$(slot_of .)"
    rm "$(git rev-parse --absolute-git-dir)/bloodtree.overlay"
    before=$("$bt" status)
    "$bt" overlay ../../seed >/dev/null
    test "$("$bt" status)" = "$before"
    echo "ok: new dates don't show as touched files"
}

link_into_main() {
    fresh link_into_main
    ln -s "$PWD/file" door
    git add door
    git commit -qm door
    reject "$bt" new one
    grep -q 'The link door leads into the main folder' "$root/out"
    test ! -e ../repo.trees/one
    reject git rev-parse --verify refs/heads/one
    no_slots
    echo "ok: new refuses a link into the main folder"
}

lost_layer() {
    fresh lost_layer
    one=$("$bt" new one)
    slot=$(slot_of "$one")
    (cd "$one" && "$bt" unmount)
    rm -r "$slot"
    reject "$bt" rm one
    test -f "$one/file"
    "$bt" rm one --force
    test ! -e "$one"
    test "$(git worktree list | wc -l)" -eq 1
    echo "ok: rm --force when the private layer is gone"
}

moved_repo() {
    fresh moved_repo
    one=$("$bt" new one)
    view=$(cd "$one" && "$bt" overlay)
    echo private > "$view/object"
    cd "$here"
    mv repo moved
    cd moved
    git worktree repair "$one" 2>/dev/null
    test "$(cd "$one" && "$bt" overlay)" = "$view"
    test "$(cat "$view/object")" = private
    "$bt" rm one
    no_slots
    echo "ok: the private layer follows a repository that moved"
}

folder_gone() {
    fresh folder_gone
    one=$("$bt" new one)
    rm -r "$one"
    "$bt" rm one
    reject grep -F "$here" /proc/self/mountinfo
    no_slots
    echo "ok: rm cleans up after a folder that is already gone"
}

stuck_checkout() {
    fresh stuck_checkout
    one=$("$bt" new one)
    mkdir "$one/stuck"
    echo stuck > "$one/stuck/file"
    chmod 555 "$one/stuck"
    reject "$bt" rm one --force
    grep -q 'stuck' "$root/out"
    test "$(git worktree list | wc -l)" -eq 1
    no_slots
    echo "ok: no private layer is left when git can't delete the checkout"
}

stuck_layer() {
    fresh stuck_layer
    one=$("$bt" new one)
    view=$(cd "$one" && "$bt" overlay)
    mkdir "$view/stuck"
    echo stuck > "$view/stuck/file"
    chmod 555 "$view/stuck"
    "$bt" rm one
    test ! -e "$one"
    no_slots
    echo "ok: read-only folders in the private layer"
}

other_device() {
    # Only root can give the disk another device number, as a reboot may: look at what is kept to know the seed by.
    fresh other_device
    one=$("$bt" new one)
    test "$(cat "$(slot_of "$one")/identity")" = "$(LC_ALL=C TZ=UTC0 stat -c %i:%w ../seed)"
    echo "ok: the seed is not known by its device number"
}

sandbox() {
    fresh sandbox
    one=$("$bt" new one)
    cd "$one"
    view=$("$bt" overlay)
    # Stopped between the mount and the note about it.
    rm "$(slot_of .)/mount"
    test "$("$bt" overlay)" = "$view"
    if bwrap --dev-bind / / true 2>/dev/null; then
        test "$(bwrap --dev-bind / / --chdir "$one" "$bt" overlay)" = "$view"
        # As agents do it: all read-only but the project, whose mounts are then there twice.
        test "$(bwrap --ro-bind / / --dev /dev --bind "$here" "$here" --chdir "$one" "$bt" overlay)" = "$view"
        test "$(bwrap --ro-bind / / --dev /dev --bind "$here" "$here" --bind "${view%/view}" "${view%/view}" --chdir "$one" "$bt" overlay)" = "$view"
        echo "ok: the same mount seen from a sandbox"
    else
        echo "skipped: the same mount seen from a sandbox needs bwrap"
    fi
}

dead_daemon() {
    fresh dead_daemon
    one=$("$bt" new one)
    cd "$one"
    view=$("$bt" overlay)
    echo private > "$view/object"
    pkill -9 -f "upperdir=${view%/view}/upper"
    sleep 0.2
    reject cat "$view/object"
    test "$("$bt" overlay)" = "$view"
    test "$(cat "$view/object")" = private
    pkill -9 -f "upperdir=${view%/view}/upper"
    sleep 0.2
    cd "$here/repo"
    "$bt" rm one
    no_slots
    echo "ok: a dead fuse-overlayfs is mounted again"
}

nested() {
    fresh nested
    outer=$("$bt" new outer)
    view=$(cd "$outer" && "$bt" overlay)
    git worktree add -q -b inner "$outer/sub/inner"
    rm "$outer/sub/inner/.git"
    reject "$bt" rm inner --force
    mountpoint -q "$view"
    echo "ok: rm of a damaged worktree leaves the one around it alone"
}

at_once() {
    fresh at_once
    one=$("$bt" new one)
    admin=$(git -C "$one" rev-parse --absolute-git-dir)
    (
        flock -n 6
        reject timeout 10 "$bt" rm one
        grep -q 'Retry when the worktree is idle' "$root/out"
    ) 6>"$admin/bloodtree.overlay.lock"
    echo "ok: rm refuses to wait for an ongoing adoption"
    cd "$one"
    view=$("$bt" overlay)
    "$bt" unmount
    for i in 1 2 3 4; do "$bt" overlay > "$here/out$i" 2>&1 & done
    wait
    for i in 1 2 3 4; do test "$(cat "$here/out$i")" = "$view"; done
    echo "ok: overlay commands at the same time wait for each other"
}

adopted_marks() {
    fresh adopted_marks
    git worktree add -q -b one ../one
    cd ../one
    "$bt" adopt
    sleep 1.1 # git compares whole seconds
    echo edited > file
    echo one > file
    test "$("$bt" status)" = ' = file'
    # An adoption that stopped after the mount.
    admin=$(git rev-parse --absolute-git-dir)
    rm "$admin/bloodtree.touched" "$admin/bloodtree.index"
    "$bt" adopt
    test -e "$admin/bloodtree.touched"
    echo "ok: an adopted worktree remembers touched files"
}

left_behind() {
    fresh left_behind
    printf '.env\nnode_modules/\n*.local\n' > .gitignore
    git add .gitignore
    git commit -qm ignore
    echo secret > .env
    echo mine > a.local
    mkdir node_modules
    echo module > node_modules/module
    git config --add bloodtree.skip a.local
    git config --add bloodtree.skip missing.local
    one=$("$bt" new one 2>"$here/said")
    test -f "$one/file"
    test ! -e "$one/.env"
    grep -q '\.env.*node_modules' "$here/said"
    grep -q 'nothing in the main folder matches missing.local' "$here/said"
    grep -qF "CARGO_BUILD_BUILD_DIR='$(slot_of "$one")/view'" "$here/said"
    reject grep -F a.local "$here/said"
    mkdir "$one/node_modules"
    echo local > "$one/node_modules/private"
    reject "$bt" rm one
    test "$(cat "$one/node_modules/private")" = local
    echo "ok: rm preserves local files even when main has the same ignored folder"
    echo "ok: new says what an overlay leaves behind"
}

for case in old_checkout hard_link stopped no_mount submodule touch_marks link_into_main lost_layer moved_repo folder_gone stuck_checkout stuck_layer other_device sandbox dead_daemon nested at_once adopted_marks left_behind; do
    "$case"
done
