{ pkgs, ... }:
let
  # A one-off fetch of a PR into refs/remotes/pr/<n> leaves a ref that no
  # configured refspec maps, so later fetches never prune it.
  # Refuse to create or move such refs. Deleting one, or rewriting it with its
  # current value as pack-refs does, stays allowed. "prepared" sees the targets
  # of symbolic refs, which "preparing" leaves unresolved. Git runs this for
  # every ref update, and dash starts in about half the time of bash.
  blockPrRefs = pkgs.writers.writeDash "block-pr-refs" ''
    case $1 in preparing | prepared) ;; *) exit 0 ;; esac
    status=0
    while read -r _old new ref; do
      case $ref in refs/remotes/pr/*) ;; *) continue ;; esac
      case ''${ref#refs/remotes/pr/} in "" | *[!0-9]*) continue ;; esac
      case $new in *[!0]*) ;; *) continue ;; esac
      [ "$(git show-ref --verify --hash "$ref" 2>/dev/null)" = "$new" ] && continue
      echo "error: the global git config refuses $ref, because later fetches would never prune it." >&2
      status=1
    done
    if [ $status -ne 0 ]; then
      echo "Read a pull request with: gh pr diff <n>, or gh pr view <n>" >&2
      echo "Fetch its commits with: git fetch origin refs/pull/<n>/head, then use FETCH_HEAD" >&2
      echo "Run its code in: git worktree add --detach <dir> FETCH_HEAD" >&2
    fi
    exit $status
  '';
in
{
  programs.git = {
    enable = true;
    # SourceGit runs git with credential.helper=manager unless told to use
    # libsecret, and only gitFull ships git-credential-libsecret.
    package = pkgs.gitFull;
    lfs.enable = true;
    settings = {
      user = {
        name = "Omer Faruk Oruc";
        email = "omerfarukoruc35@gmail.com";
      };
      init.defaultBranch = "main";
      pull.rebase = false;
      fetch.prune = true;
      push.autoSetupRemote = true;
      include.path = "~/.config/git/local-signing.inc";
      url."git@github.com:".pushInsteadOf = "https://github.com/";
      core.sshCommand = "ssh -o ServerAliveInterval=30 -o ServerAliveCountMax=10";
      hook.block-pr-refs = {
        event = "reference-transaction";
        command = "${blockPrRefs}";
      };
    };
  };

  programs.gh = {
    enable = true;
    extensions = [ pkgs.gh-stack ];
    settings = {
      git_protocol = "ssh";
      prompt = "enabled";
    };
  };
}
