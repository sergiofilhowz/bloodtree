#!/bin/sh
# Inside the container: proves the Linux program on a disk that shares blocks (Btrfs) and on one that doesn't (ext4), there also
# with build overlays, as an ordinary user.
set -e
apk add -q git btrfs-progs e2fsprogs coreutils diffutils procps fuse3 fuse-overlayfs bubblewrap >/dev/null
for kind in btrfs ext4; do
    truncate -s 400M /$kind.img
    mkfs.$kind -q /$kind.img
    mkdir -p /$kind
    mount -t $kind -o loop /$kind.img /$kind
    mkdir /$kind/proof
done
echo "== btrfs"
sh /b/smoke.sh /b/dist/bloodtree-linux-x64 /btrfs/proof shares
echo "== ext4"
sh /b/smoke.sh /b/dist/bloodtree-linux-x64 /ext4/proof copies
echo "== overlays on ext4"
adduser -D ordinary
install -d -o ordinary /ext4/overlay /mnt/overlay
mount --bind /ext4/overlay /mnt/overlay # Ubuntu's AppArmor, also from outside, lets fusermount3 mount in /mnt and not in /ext4
su ordinary -c 'TMPDIR=/mnt/overlay sh /b/smoke-overlay.sh /b/dist/bloodtree-linux-x64'
