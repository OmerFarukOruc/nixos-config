RECOVERY KIT: $title

This folder opens the encrypted files of one domain, "$domain", without any of
your computers. It needs this folder, its passphrase and any x86_64 Linux.

Key fingerprint: $fingerprint
Files copied:    $refreshed

OPEN THE FILES

1. Start a computer from a Linux live USB stick, for example Ubuntu, and pick
   "Try". A live system keeps nothing on the disk. Stay offline.
2. Plug this stick in and open a terminal in this folder.
3. Check the kit. It asks for the passphrase and shows names only:

     sh restore.sh check

   It stops first if this computer can write its memory to a disk. Then run
   "sudo swapoff -a" and try again.

4. Write every file, readable, into memory:

     sh restore.sh all /dev/shm/open

   The files in /dev/shm/open are NOT encrypted. They disappear when you turn
   the computer off. Never copy them to a disk or a stick.

IF YOU FORGOT THE PASSPHRASE

Use the printed page of this domain. It holds the same key:

     sh restore.sh --page check
     sh restore.sh --page all /dev/shm/open

GIVE A NEW COMPUTER ACCESS

1. On the new computer, open a terminal in this folder and make a key that
   stays on that computer:

     cp -r tools ~/tools && chmod +x ~/tools/*
     mkdir -p ~/.config/sops/age
     ~/tools/age-keygen -o ~/.config/sops/age/keys.txt

2. In a clone of the repository, put the "public key" it printed into
   .sops.yaml, next to the recovery key. Then, for each encrypted file:

     sh /path/to/this/folder/restore.sh sops updatekeys --yes FILE

3. Commit and push. The new computer now opens the files by itself.

WHERE THE FILES COME FROM

$sources

They can be newer there than on this stick.

WHAT IS IN THIS FOLDER

identity.age     the secret key, encrypted with the passphrase
recipient.txt    the public key that files are encrypted to; not a secret
files/           the encrypted files; files.txt lists them
tools/           age $age and sops $sops, for any x86_64 Linux
restore.sh       the commands above
kit.json         what this kit was made from
SHA256SUMS       checksums; restore.sh compares them first
