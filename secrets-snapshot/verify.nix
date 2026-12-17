# Verifies a staged secrets snapshot against the lock of the public revision
# that is being evaluated, and returns it. Every failure throws, so an
# evaluation that lacks the reviewed snapshot reaches no derivation. Uses
# builtins only; see README.md for the formats.
{
  # The parsed lock the revision commits: { schema, kind, hosts.<host> = digest }.
  lock,
  host,
  # "live" for a host's system, "fixture" for public CI.
  kind,
  # The staged snapshot directory, such as a flake input that the caller
  # overrides with path:<staged directory>.
  src,
  # The file names the host's configuration reads.
  needs ? [ ],
}:
let
  # The one schema this revision reads. It is not an argument, so no caller
  # can make this guard accept another.
  schema = import ./schema.nix;
  inherit (builtins)
    attrNames
    filter
    fromJSON
    hashFile
    hashString
    match
    pathExists
    readDir
    readFile
    ;
  dir = "${src}";
  refuse =
    why:
    throw "secrets snapshot for ${host}: ${why}. A ${kind} system evaluates only with the snapshot whose digest this revision's lock names.";
  manifestFile = "${dir}/manifest.json";
  manifestText = readFile manifestFile;
  manifest = fromJSON manifestText;
  digest = hashString "sha256" manifestText;
  expected = lock.hosts.${host} or null;
  top = readDir dir;
  present = if pathExists "${dir}/files" then readDir "${dir}/files" else { };
  names = attrNames (manifest.files or { });
  badNames = filter (n: match "[A-Za-z0-9][A-Za-z0-9._-]*" n == null) names;
  irregular = filter (n: present.${n} != "regular") (attrNames present);
  corrupt = filter (n: hashFile "sha256" "${dir}/files/${n}" != manifest.files.${n}) names;
  missing = filter (n: !(manifest.files ? ${n})) needs;
  show = v: if builtins.isString v || builtins.isInt v then toString v else "none";
in
if (lock.schema or null) != schema then
  refuse "the lock has schema ${show (lock.schema or null)}, and this revision reads schema ${toString schema}"
else if (lock.kind or null) != kind then
  refuse "the lock is of kind ${show (lock.kind or null)}"
else if expected == null then
  refuse "the lock names no snapshot for the host"
else if !(pathExists manifestFile) then
  refuse "no staged snapshot was supplied: ${dir} has no manifest.json"
else if
  attrNames top != [
    "files"
    "manifest.json"
  ]
  || top.files != "directory"
  || top."manifest.json" != "regular"
then
  refuse "the snapshot holds entries other than manifest.json and files/"
else if digest != expected then
  refuse "its manifest digest ${digest} differs from ${expected}, the one the lock names"
else if (manifest.schema or null) != schema then
  refuse "the snapshot has schema ${show (manifest.schema or null)}"
else if (manifest.kind or null) != kind then
  refuse "the snapshot is of kind ${show (manifest.kind or null)}"
else if (manifest.host or null) != host then
  refuse "the snapshot was made for ${show (manifest.host or null)}"
else if badNames != [ ] || attrNames present != names then
  refuse "its files differ from its manifest"
else if irregular != [ ] then
  refuse "it holds entries that are not regular files"
else if corrupt != [ ] then
  refuse "files do not match their manifest hashes"
else if missing != [ ] then
  refuse "it lacks files the configuration reads"
else
  {
    inherit digest host kind;
    inherit (manifest) schema;
    # Paths in the snapshot, such as a sopsFile.
    files = builtins.listToAttrs (
      map (n: {
        name = n;
        value = "${dir}/files/${n}";
      }) names
    );
    # The text a system writes to etc/secrets-snapshot. The installers accept a
    # system only when this is, byte for byte, the live snapshot that the lock
    # names for the host (check_secrets_layout in scripts/lib/deploy-target.sh).
    marker = "kind=${kind}\nhost=${host}\ndigest=${digest}\n";
  }
