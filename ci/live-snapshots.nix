# Synthetic private folders for the VM tests of the installers, with the bundles
# that scripts/deliver-secrets.sh makes of them. The versions one, two and own
# differ in the value of the secret "probe", and the files of own name the hosts'
# age identities instead of their SSH host keys. Every key is made here and opens
# nothing else. The output holds:
#   keys/<host>              the SSH host key that decrypts the host's files
#   keys/<host>.identity     the age identity that decrypts those of own
#   tracked/<host>.yaml      the host's file before any snapshot, probe "tracked"
#   <version>/private        policy.json and secrets/
#   <version>/bundles        lock.json and a bundle for each host
#   <version>/<host>         the unpacked bundle of the host
#   <version>/<host>.marker  what a system built with it carries
{
  pkgs,
  hosts,
}:
let
  toolchain = import ../secrets-toolchain { inherit pkgs; };
  snapshot = import ../secrets-snapshot { inherit pkgs; };
in
pkgs.runCommand "live-snapshots"
  {
    nativeBuildInputs = [
      toolchain.package
      snapshot.resolver
      pkgs.gnutar
      pkgs.jq
      pkgs.openssh
      pkgs.ssh-to-age
    ];
    HOSTS = hosts;
  }
  ''
    mkdir -p $out/keys $out/tracked
    # Classic keys, like the hosts' own: an SSH host key gives an X25519 one.
    admin=$(age-keygen -pq=false 2>/dev/null | sed -n 's/^# public key: //p')
    policy=$(jq -n --arg admin "$admin" '{schema: 1, admins: [$admin], hosts: {}, files: {"shared.yaml": []}}')
    identities='{}'
    for host in $HOSTS; do
      ssh-keygen -q -t ed25519 -N "" -C "$host" -f $out/keys/$host
      policy=$(jq --arg h $host --arg key "$(ssh-to-age <$out/keys/$host.pub)" \
        '.hosts[$h] = $key | .files[$h + ".yaml"] = [$h] | .files["shared.yaml"] += [$h]' <<<"$policy")
      age-keygen -o $out/keys/$host.identity
      identities=$(jq --arg h $host --arg key "$(age-keygen -y $out/keys/$host.identity)" '.[$h] = $key' <<<"$identities")
    done
    # encrypt NAME VALUE READERS
    encrypt() {
      jq -n --arg value "$2" '{probe: $value, "install-reports-app-id": $value, "install-reports-key": $value, "agents-private-values": "nothing-private"}' |
        sops --config /dev/null encrypt --age "$3" --filename-override "$1" --input-type json --output-type yaml
    }
    readers() {
      jq -r --arg f "$1" '[.admins[], .hosts[.files[$f][]]] | join(",")' <<<"$policy"
    }
    for host in $HOSTS; do
      encrypt $host.yaml tracked "$(readers $host.yaml)" >$out/tracked/$host.yaml
    done
    for version in one two own; do
      if [ $version = own ]; then
        policy=$(jq --argjson own "$identities" '.hosts = $own' <<<"$policy")
      fi
      private=$out/$version/private
      mkdir -p $private/secrets
      printf '%s\n' "$policy" >$private/policy.json
      for file in $(jq -r '.files | keys[]' <<<"$policy"); do
        encrypt $file $version "$(readers $file)" >$private/secrets/$file
      done
      secrets-snapshot bundle $private/policy.json $private/secrets $out/$version/bundles
      for host in $HOSTS; do
        digest=$(jq -r --arg h $host '.hosts[$h]' $out/$version/bundles/lock.json)
        mkdir $out/$version/$host
        tar -C $out/$version/$host -xf $out/$version/bundles/$host-$digest.tar
        printf 'kind=live\nhost=%s\ndigest=%s\n' $host $digest >$out/$version/$host.marker
      done
    done
  ''
