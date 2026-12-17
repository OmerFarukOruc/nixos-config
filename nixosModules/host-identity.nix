# The host's own age identity, for the sops files encrypted to it. sops-nix makes
# it on the host at the first activation that finds none, with age-keygen, whose
# default is a hybrid post-quantum key, and nothing in this repository copies it off the host.
#
# sops-nix reads it next to the SSH host key in sops.age.sshKeyPaths, so a host
# opens a file that names either one. A host whose files all name this identity
# sets sops.age.sshKeyPaths = [ ], and its SSH host key then only proves who it is.
# scripts/host-identity.sh prints the recipient and which key opens each file.
{
  sops.age = {
    keyFile = "/var/lib/sops-nix/key.txt";
    generateKey = true;
  };
}
