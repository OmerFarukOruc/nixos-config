"""Checks on calls that run git or gh: a push that rewrites main or skips the repository's hooks, a `git add` that
stages everything (a dry run, `-n` or `--dry-run` without a later `--no-dry-run`, stages nothing and passes unless
`-e`, `-p` or `-i` makes git stage anyway) or a `git commit` without a pathspec, a merge or label that bypasses
`pr-land`, a HEAD move in a repository's main checkout, a `git worktree add` outside the worktrees folder, a GitHub
post that still holds a placeholder, and a public GitHub post that holds a private value or a token.

The agent that update-fixer starts on devbox works on a `fix/update-held-*` branch and only commits: the timer that
started it checks the commit and pushes it. So a push from such a branch is refused.

Sessions share a main checkout's index, so a commit without a pathspec can take files another session staged. It passes
where the command certainly works (Call.certain_directory) in a linked worktree or under /tmp or $TMPDIR, whose
index belongs to one session. A `git add` that stages everything passes only under /tmp or $TMPDIR, because elsewhere it
can also take a secret or a build result that nobody ignored. A commit that git refuses to make partial, the one that
concludes a merge, cherry-pick or revert, passes, and so does a dry run (`--dry-run`, `--short`, `--porcelain`,
`--long`), unless a later `--no-<option>` cancels it. A commit with `-i` or
`--include` is refused, `--amend` included. In a repository's main checkout, a `git add -u` (`--update`) without a
pathspec is refused, because it stages the tracked edits of every session working there, and so is a `git commit
--amend` without a pathspec or with one that covers the whole tree, because it takes whatever the shared index holds;
`--amend --only` without a path and `--amend --pathspec-from-file` pass. A linked worktree's index belongs to one
session, so both pass there, and so does a call whose directory the checks cannot follow: a wrapper that moves it
(`env -C`, `direnv exec <dir>`), `pushd`, or a `GIT_DIR` or `GIT_WORK_TREE` setting.

Sessions share a repository's main checkout, so a `git checkout <rev>`, `git switch`, or `git reset --hard` there
changes the files under every other session working in it. A linked worktree is a session's own, and so are the
default branch, a path restore (`git checkout -- <path>` or `git checkout <path>`), a soft or mixed reset, and a
clone under /tmp or $TMPDIR. A checkout is the main one when its git dir is the common git dir.

The shared rules let an agent rebase a published branch, and `--force-with-lease` refuses to push when the remote
branch moved since the last fetch, so a lease push to a branch the command names passes. The label check does not
read a label that comes from a file inside a value (`-F 'labels[]=@file'`), from `$(cat file)`, or from a pipe into
`xargs`; it does read an `--input` file.

Sessions share a main checkout's files too, so there a call that throws away uncommitted work across the whole checkout
is refused: a `git reset --hard` with any target, and a `git restore` (unless it only unstages with `--staged`), `git
checkout` of paths, `git clean` (unless a dry run or `-i`, which asks first) or `git stash` (`push` or `save`) whose
pathspec reaches the checkout's root from where it runs: none for `clean` at the root and for `stash` anywhere, `.` at
the root, `..` from a direct subfolder, `:/`, a glob such as `*`, or exclusions only. Options count in argument order,
so `--no-dry-run` after `-n` cancels the dry run. A pathspec of named files, of a subfolder, of `?` or an empty one
(which git refuses) passes, and so do `git restore` and `git checkout` without one (git changes nothing), `-h`,
`--help`, the other stash subcommands (`list`, `show`, `pop`, `apply`, `drop`, `branch` and the rest) and
`--pathspec-from-file`. The check passes a command whose folder it cannot follow: one with a GIT_DIR, GIT_WORK_TREE
or GIT_COMMON_DIR setting, a `--git-dir` or `--work-tree` option, an `env -C` or `direnv exec`, or a `pushd`.

The public post check runs `public-text-check` on the command text and the body files of each gh call that posts text: an
issue, pull request, discussion, release or gist, and a `gh api` request that writes. When the body comes from stdin, a
variable or a substitution, it also reads the other files the call names, except one that only sets a GitHub token; of
those with a NUL byte it reads the smallest, up to 1 MiB together. After a hit it looks up the visibility of each repository the call posts to and refuses the call unless every one is
private; a gist counts as public. A check that fails or runs out of time refuses like a hit, and a host without the
command passes the post. The check does not see the text that a script posts by itself, the output of a program that
feeds gh, a file that a program writes in the same call or whose name the call computes, the part of a file after its
first 1 MiB, attachments, commit text that `gh pr create --fill` takes, and what other gh commands publish, such as
`gh project` items and the description `gh repo edit` sets.

Every check but the commit pathspec check fails open: a command that does not parse, a directory git cannot read, or a
file that cannot be read lets the call through. A commit without a pathspec whose repository git cannot read is refused,
because the hook cannot tell whether it concludes a merge, cherry-pick or revert. The placeholder check also searches
the raw command text, so a command that does not parse still gets that search. The public post check refuses only in the
cases named above.
"""
import dataclasses
import os
import re
import shutil
import subprocess
import time

from bash_call import DECLARERS, unquoted
from checkouts import git as git_output
from checkouts import is_shared_checkout, private_checkout

PLACEHOLDER = re.compile(
    r"\d+x{3,}\b|\bX{3,}\b|\bTBD\b|<\s*(?:fill|placeholder|todo|insert)[^>]*>",
    re.IGNORECASE,
)
MKTEMP_TEMPLATE = re.compile(r"X{3,}")
GH_VALUE_OPTIONS = {"-R", "--repo", "--hostname"}
GH_LONG = "|".join(re.escape(option) for option in sorted(GH_VALUE_OPTIONS) if option.startswith("--"))
GH_SHORT = "".join(re.escape(option[1:]) for option in sorted(GH_VALUE_OPTIONS) if not option.startswith("--"))
GH_OPTION = rf"(?:\s+(?:(?:{GH_LONG})(?:\s+|=)|-[{GH_SHORT}]\s*)\S+)*"
POSTING = re.compile(rf"\bgh{GH_OPTION}\s+(?:(?:issue|pr){GH_OPTION}\s+(?:comment|create|new|edit|review|close|revert)|api\b)")
# Bytes of a post body file that the check reads (guess); GitHub takes at most 65536 characters in a body.
PLACEHOLDER_CAP = 1 << 20
FORCE_FLAGS = {"--force"}
LEASE_FLAGS = {"--force-with-lease", "--force-if-includes"}
DEFAULT_BRANCHES = {"main", "master"}
# `git push` options that may take the next word as their value.
PUSH_VALUE_OPTIONS = {"--push-option", "--repo", "--receive-pack", "--exec"}
PUSH_VALUE_LETTERS = "o"
LABEL = "automerge"
# The short options of each command that take a value, as a bundle such as `-dl automerge` reads them: `-f` is a
# value for `gh api` and a flag for `gh pr create`.
CREATE_VALUES = "aBbFHlmprRTt"
EDIT_VALUES = "BbFmRt"
COMMENT_VALUES = "bF"
POST_VALUES = {"create": CREATE_VALUES, "edit": EDIT_VALUES, "comment": COMMENT_VALUES, "review": COMMENT_VALUES,
               "close": "cr", "reopen": "c", "merge": "AbFt", "revert": "bFt"}
RELEASE_VALUES = "Fnt"
DISCUSSION_VALUES = "bcFlt"
GIST_VALUES = "adfr"
API_VALUES = "FfHpqXt"
API_VALUE_OPTIONS = {"--cache", "--field", "--header", "--hostname", "--input", "--jq", "--method", "--preview",
                     "--raw-field", "--template"}
# The gh commands that publish text, besides `gh api`.
TEXT_POSTS = {"issue": set(POST_VALUES), "pr": set(POST_VALUES), "discussion": {"create", "edit", "comment"},
              "release": {"create", "edit"}, "gist": {"create", "edit"}}
# The options whose value is the text of a post, and their short letters. `gh pr review --comment` takes no value.
TEXT_OPTIONS = {"--body", "--title", "--comment", "--notes", "--subject"}
TEXT_LETTERS = set("btcn")
# Options of those commands that take no value, so the word after one can be the issue or pull request.
FLAG_OPTIONS = {"--admin", "--approve", "--auto", "--comment", "--create-if-none", "--delete-branch", "--delete-last",
                "--disable-auto", "--draft", "--edit", "--edit-last", "--editor", "--merge", "--rebase",
                "--remove-milestone", "--remove-parent", "--remove-type", "--request-changes", "--squash", "--web", "--yes"}
# `gh api` endpoints that render the text they get and publish nothing.
RENDER_PATH = re.compile(r"/?markdown(?:/raw)?")
API_REPOSITORY = re.compile(r"(?:https://api\.github\.com)?/?repos/([^/?]+)/([^/?]+)")
POST_URL = re.compile(r"https?://github\.com/([^/\s]+/[^/\s]+)/(?:issues|pull|discussions|releases)/\S+")
REPOSITORY_NAME = re.compile(r"(?:https?://github\.com/)?[\w.][\w.-]*(?:/[\w.][\w.-]*){1,2}")
TOKEN_SETTING = re.compile(r"(?:GH|GITHUB)(?:_ENTERPRISE)?_TOKEN=")
TEXT_CHECK = "public-text-check"
TEXT_HIT = re.compile(rf"{TEXT_CHECK}: (.+) in stdin, line (\d+)")
TEXT_CHECK_SECONDS = 4
LOOKUP_SECONDS = 3
# Characters of the text of one call that the check reads (guess): it takes 8 MB of ASCII text in 1.8 s.
TEXT_CAP = 8 << 20
# The git subcommands whose `--no-verify` skips a hook, and the `git commit` short options that take a value, so `-mn`
# is a message and not `-n`.
VERIFY_COMMANDS = {"commit", "push", "merge", "rebase", "am"}
COMMIT_VALUES = "mFCct"
# `git commit` short options whose value may only follow attached, as in `-uno` or `-Skey`.
COMMIT_ATTACHED = "uS"
# `git branch` options that take the next word as a value, even when it starts with a dash, as in `--sort -authordate`.
BRANCH_VALUE_OPTIONS = {"--sort", "--format", "--contains", "--no-contains", "--merged", "--no-merged", "--points-at"}
# `gh api` paths that write a PR's labels: `issues/N/labels`, `issues/N` (PATCH takes a labels list), and `labels`.
LABEL_PATH = re.compile(r"(?:^|/)(?:labels(?:/|$)|issues/[^/]+(?:/labels(?:/[^/]*)?)?$)")
# Bytes of a `gh api --input` file that the hook reads (guess); a request body that sets labels is far smaller.
INPUT_CAP = 1 << 20


# Options that create a branch or detach HEAD, so the call moves HEAD whatever else it names.
MOVING = {"-b", "-B", "-c", "-C", "--create", "--force-create", "--orphan", "--detach", "-d"}
HARD_RESETS = {"--hard", "--keep", "--merge"}
CHECKOUT_REASON = (
    "This is the repository's main checkout, which other sessions share, and this call moves its HEAD. Work on "
    "another revision in your own worktree, as the worktrees skill says: `wt switch --create <type>/<slug> --no-cd` "
    "for a branch, `git worktree add --detach ~/Desktop/workspace/worktrees/<repo>/review-<sha7> <rev>` for a "
    "revision. Omer can still run it himself with the `!` prefix."
)
WORKTREE_ROOT = os.path.expanduser("~/Desktop/workspace/worktrees")
WORKTREE_REASON = (
    "This `git worktree add` puts the worktree outside ~/Desktop/workspace/worktrees/<repo>/, the layout the worktrees "
    "skill and pr-land use. For a branch run `wt switch --create <type>/<slug> --base origin/main --no-cd`; for a "
    "revision run `git worktree add --detach ~/Desktop/workspace/worktrees/<repo>/review-<sha7> <rev>`. Write the path "
    "as an absolute one when an earlier `cd` in the same call changes the directory."
)
ADD_VALUE_OPTIONS = {"--reason"}
HEAD_MOVING_VERBS = {"commit", "rebase", "merge", "cherry-pick", "am", "revert"}
SHARED_INDEX = "Sessions share the checkout's index, so this takes files another session left there."
STAGE_ALL_REASON = ("Stage the paths you changed by name: `git add -- <path>...`, with no `-A`, `--all`, `.`, `:/` or "
                    f"other pathspec that covers the whole tree. {SHARED_INDEX}")
COMMIT_ALL_REASON = ("Stage new files with `git add -- <path>...`, then commit by name: `git commit -m <msg> -- "
                     f"<path>...`, without `-a`. {SHARED_INDEX}")
UPDATE_ALL_REASON = ("In a repository's main checkout, name the paths you changed: `git add -u -- <path>...`. "
                     "Sessions share the checkout's files, so this stages tracked edits another session made.")
AMEND_REASON = ("In a repository's main checkout, amend with your paths named: `git commit --amend -m <msg> -- "
                "<path>...`, or `git commit --amend --only` to change only the message. "
                f"{SHARED_INDEX}")
PATHSPEC_REASON = ("Commit only your paths, named after `--`: `git commit -m <msg> -- <path>...`, with no `-i` and no "
                   f"pathspec that covers the whole tree. {SHARED_INDEX} A linked worktree of your own needs no paths.")
UNREADABLE_REASON = ("git could not read the repository this commit targets, so the hook cannot tell whether it "
                     "concludes a merge, cherry-pick or revert. Commit with `-- <path>...`, or check the `-C` path.")
CHAINED_SEQUENCER_REASON = ("Run the commit that concludes a merge, cherry-pick or revert in its own call, because "
                            "the git command before it in this call changes what that commit takes.")
DIRECTORY_SETTINGS = re.compile(r"\bpushd\b|\bGIT_(?:DIR|WORK_TREE)=")
SEQUENCER_HEADS = ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD")
COMMIT_SHORT_NAMES = {"--all": "a", "--include": "i", "--only": "o"}
COMMIT_LONG_OPTIONS = {
    "--message": True, "--file": True, "--reuse-message": True, "--reedit-message": True, "--template": True,
    "--author": True, "--date": True, "--cleanup": True, "--fixup": True, "--squash": True, "--trailer": True,
    "--pathspec-from-file": True, "--all": False, "--amend": False, "--include": False, "--only": False,
    "--interactive": False, "--patch": False, "--quiet": False, "--verbose": False, "--dry-run": False,
    "--short": False, "--branch": False, "--porcelain": False, "--long": False, "--null": False, "--signoff": False,
    "--no-verify": False, "--verify": False, "--allow-empty": False, "--allow-empty-message": False,
    "--no-edit": False, "--no-verbose": False, "--edit": False, "--reset-author": False, "--status": False,
    "--no-status": False,
    "--no-post-rewrite": False, "--untracked-files": False, "--gpg-sign": False, "--no-gpg-sign": False,
    "--pathspec-file-nul": False,
}
COMMIT_THEN_PUSH_REASON = (
    "This pushes even when the `git commit`, `rebase`, `merge`, `cherry-pick`, `am` or `revert` before it fails, "
    "and then publishes whatever HEAD already held: Omer's unpushed commits, or the half-finished state of a "
    "stopped rebase, which closes a PR whose head then equals main. Join the two with `&&`, or push in a later "
    "call after the first exits 0 and `git status` shows no rebase in progress."
)


def _gh_words(args):
    """(group, verb, rest) of the words after `gh`. gh's own options that take a value, such as `-R o/r`, may sit
    anywhere before the verb. For `gh api` the word after the group is the endpoint, so the verb is "" and rest holds
    every word after the group. The verb `new` reads as `create`, which gh gives it as an alias."""
    at, k = [], 0
    while k < len(args):
        if args[k].startswith("-"):
            k += 2 if args[k] in GH_VALUE_OPTIONS else 1
            continue
        at.append(k)
        k += 1
        if len(at) == 2 or args[at[0]] == "api":
            break
    if not at:
        return "", "", []
    if len(at) == 1:
        return args[at[0]], "", args[at[0] + 1:]
    verb = "create" if args[at[1]] == "new" else args[at[1]]
    return args[at[0]], verb, [a for j, a in enumerate(args) if j not in at]


def _short_bundle(word, values, attached=""):
    """The letters of the short-option bundle word, such as `-dx`, up to the first letter that takes a value, the text
    after that letter or None when no letter takes one, and whether the value is the next word: a letter in values
    takes that text, or the next word when the text is empty; a letter in attached takes only that text."""
    for at, letter in enumerate(word[1:], 2):
        if letter in values or letter in attached:
            rest = word[at:]
            return word[1:at], rest, letter in values and not rest
    return word[1:], None, False


def _short_letters(args, values):
    """The short options of the words args before `--`, each as `-<letter>`, reading bundles such as `-fb`."""
    words = args[:args.index("--")] if "--" in args else args
    return {"-" + letter for word in words if word.startswith("-") and not word.startswith("--") and len(word) > 1
            for letter in _short_bundle(word, values)[0]}


def _force_push_reason(args):
    """Why the `git push` words args may not run, or None. A lease push passes only when each refspec names its
    branch literally and none is main or master; a bare refspec such as `HEAD` pushes a branch the words do not show."""
    bare = lease = False
    positional, k = [], 0
    while k < len(args):
        arg, k = args[k], k + 1
        if arg == "--":
            positional += args[k:]
            break
        name = arg.split("=", 1)[0]
        if arg.startswith("-") and not arg.startswith("--") and len(arg) > 1:
            letters, _, takes_next = _short_bundle(arg, PUSH_VALUE_LETTERS)
            bare = bare or "f" in letters
            k += takes_next
        elif name in FORCE_FLAGS:
            bare = True
        elif name in LEASE_FLAGS:
            lease = True
        elif name in PUSH_VALUE_OPTIONS and "=" not in arg:
            k += 1
        elif not arg.startswith("-"):
            positional.append(arg)
    refspecs = positional[1:]
    if bare or any(spec.startswith("+") for spec in refspecs):
        return ("`-f`, `--force`, and a `+` refspec overwrite whatever the remote branch holds. Push with "
                "`git push --force-with-lease origin HEAD:<branch>`, which refuses when the remote moved. If Omer asked "
                "for this push, he runs it himself with `! git push ...`.")
    if not lease:
        return None
    targets = [spec.rpartition(":")[2].removeprefix("refs/heads/") for spec in refspecs]
    if not targets or any(t in DEFAULT_BRANCHES or t in ("", "HEAD") or re.search(r"[$`*]", t) for t in targets):
        return ("A force-push may not rewrite main or master, and this one names no branch, names it through a "
                "variable, or names main or master. Name the branch: `git push --force-with-lease origin "
                "HEAD:<branch>`. On main, add commits on top and undo with `git revert`; if Omer asked for this "
                "push, he runs it himself with `! git push ...`.")
    return None


def _option_values(args, long_name, short, letters):
    """Every value that args give to `--long_name` or the short letter, as `--x v`, `--x=v`, `-x v`, `-xv`, `-x=v`, and
    `-x` last in a bundle such as `-dx v`. letters are the short options of the command that take a value. Words after
    `--` are not options."""
    values, k = [], 0
    while k < len(args):
        arg, k = args[k], k + 1
        if arg == "--":
            break
        if arg.startswith("--"):
            name, equals, value = arg.partition("=")
            if name == "--" + long_name:
                if equals:
                    values.append(value)
                elif k < len(args):
                    values.append(args[k])
                    k += 1
        elif arg.startswith("-"):
            bundle, rest, _ = _short_bundle(arg, letters)
            if rest is not None and (rest or k < len(args)):
                value = rest[1:] if rest.startswith("=") else rest or args[k]
                k += 0 if rest else 1
                if bundle[-1] == short:
                    values.append(value)
    return values


def _has_label(values):
    return LABEL in {name.strip().lower() for value in values for name in value.split(",")}


def _api_request(args):
    """The fields and the `--input` values of the `gh api` words args, and whether the request writes."""
    fields = _option_values(args, "field", "F", API_VALUES) + _option_values(args, "raw-field", "f", API_VALUES)
    inputs = _option_values(args, "input", None, API_VALUES)
    methods = _option_values(args, "method", "X", API_VALUES)
    method = methods[-1].upper() if methods else "POST" if fields or inputs else "GET"
    return fields, inputs, method in ("POST", "PUT", "PATCH")


def _writes_label_through_api(args, call):
    """Whether the `gh api` call with args (uncut) sends the label with a request that writes labels. The body may
    come from a field or from `--input`: a file, or stdin. Stdin text that this command writes shows in the raw
    command; stdin from a file shows in the files that any command of the call names, such as a `<` redirect or a
    `cat file |`."""
    fields, inputs, writes = _api_request(args)
    if not writes or not any(
            len(word) <= 512 and LABEL_PATH.search(word.split("?", 1)[0]) for word in args):
        return False
    if _has_label([f.partition("=")[2] for f in fields]):
        return True
    if not inputs:
        return False
    paths = [path for name in inputs for path in call.existing_files(name)]
    if any(name == "-" or name.startswith(("/dev/", "<(")) for name in inputs):
        paths += [path for command in call.commands for path in call.named_files(command)]
    return LABEL in call.command.lower() or any(LABEL in call.read(path, INPUT_CAP).lower() for path in paths)


def _sets_upstream_without_branch(args):
    """Whether the `git branch` words args set or unset an upstream and name no branch, so git changes the
    checked-out one."""
    sets, positional, k = False, 0, 0
    while k < len(args):
        arg, k = args[k], k + 1
        if arg == "--":
            positional += len(args) - k
            break
        name, equals, _ = arg.partition("=")
        if arg.startswith("--"):
            # git takes an unambiguous prefix of a long option; shorter than these, the prefix names other options too.
            if len(name) >= len("--set-upstream-") and "--set-upstream-to".startswith(name):
                sets = True
                k += 0 if equals else 1
            elif name == "--set-upstream" or (len(name) >= len("--unset") and "--unset-upstream".startswith(name)):
                sets = True
            elif name in BRANCH_VALUE_OPTIONS:
                k += 0 if equals else 1
        elif arg.startswith("-") and len(arg) > 1:
            _, rest, takes_next = _short_bundle(arg, "u")
            if rest is not None:
                sets = True
                k += takes_next
        else:
            positional += 1
    return sets and positional == 0


def _overrides_hooks_path(options):
    """Whether the global options before the subcommand set `core.hooksPath`, as `-c` or `--config-env` does."""
    return any(name in ("-c", "--config-env") and (value or "").split("=", 1)[0].lower() == "core.hookspath"
               for name, value in options)


def _skips_hooks(command, args):
    """Whether the words args after the git subcommand command skip a hook: `--no-verify` or a prefix of it that git
    reads as it, or `-n` alone or in a bundle of `git commit` short options. Words after `--` are paths."""
    words = _commit_words(args)[0] if command == "commit" else args[:args.index("--")] if "--" in args else args
    if "n" in words and command == "commit":
        return True
    return any(len(name) >= len("--no-veri") and "--no-verify".startswith(name)
               for name in (word.partition("=")[0] for word in words))


def _long_option(word):
    """The `git commit` long option that word names exactly or as an unambiguous prefix, or None."""
    name = word.partition("=")[0]
    if name in COMMIT_LONG_OPTIONS:
        return name
    matches = [option for option in COMMIT_LONG_OPTIONS if option.startswith(name)]
    return matches[0] if len(name) > 3 and len(matches) == 1 else None


def _commit_words(args):
    """The options of the `git commit` words args, as long names and short letters, and the words after `--`, or None
    without `--`. A value option takes the next word whatever it holds, so `-m --amend` is a message."""
    options, k = set(), 0
    while k < len(args):
        word = args[k]
        if word == "--":
            return options, args[k + 1:]
        if word.startswith("--"):
            option = _long_option(word)
            negated = _long_option("--" + word[len("--no-"):]) if option is None and word.startswith("--no-") else None
            if negated:
                options.discard(negated)
                options.discard(COMMIT_SHORT_NAMES.get(negated))
            else:
                options.add(option or word)
            k += bool(COMMIT_LONG_OPTIONS.get(option) and "=" not in word)
        elif word.startswith("-") and len(word) > 1:
            letters, _, takes_next = _short_bundle(word, COMMIT_VALUES, COMMIT_ATTACHED)
            options.update(letters)
            k += takes_next
        k += 1
    return options, None


def _whole_tree(path):
    """Whether the pathspec path covers the whole tree or everything but a part of it: `.`, `./`, `..`, `:`, `:/`,
    `:(top)`, a path whose components each match every name, such as `*`, `**`, `**/*` or `?*`, or an exclusion such as
    `:!x`."""
    rest = path
    if rest.startswith(":"):
        magic = re.match(r":(\([^)]*\)|[/!^]*:?)", rest)
        if any(mark in magic.group(1) for mark in ("!", "^", "exclude")):
            return True
        rest = rest[magic.end():]
    return all(part in (".", "..") or ("*" in part and set(part) <= {"*", "?"})
               for part in os.path.normpath(rest or ".").split("/"))


def _abbreviates(name, option, shortest):
    """Whether the long option word name is option or an abbreviation of it that git reads, at least shortest long."""
    return len(name) >= len(shortest) and option.startswith(name)


@dataclasses.dataclass
class AddWords:
    """The `git add` options that the index checks read, in the order git applies them, and the pathspecs."""
    all: bool = False
    update: bool = False
    dry_run: bool = False
    interactive: bool = False
    from_file: bool = False
    paths: list = dataclasses.field(default_factory=list)


def _add_words(args):
    words, k, after_dashes = AddWords(), 0, False
    while k < len(args):
        word = args[k]
        name, eq, _ = word.partition("=")
        if after_dashes or not word.startswith("-"):
            words.paths.append(word)
        elif word in ("--", "--end-of-options"):
            after_dashes = True
        elif _abbreviates(name, "--all", "--al"):
            words.all = True
        elif _abbreviates(name, "--update", "--up"):
            words.update = True
        elif _abbreviates(name, "--no-update", "--no-u"):
            words.update = False
        elif _abbreviates(name, "--dry-run", "--d"):
            words.dry_run = True
        elif _abbreviates(name, "--no-dry-run", "--no-d"):
            words.dry_run = False
        elif any(_abbreviates(name, option, option[:4]) for option in ("--edit", "--patch", "--interactive")):
            words.interactive = True
        elif _abbreviates(name, "--pathspec-from-file", "--pathspec-fr"):
            words.from_file = True
            k += not eq
        elif _abbreviates(name, "--chmod", "--ch"):
            k += not eq
        elif not word.startswith("--"):
            for letter in word[1:]:
                words.all = words.all or letter == "A"
                words.update = words.update or letter == "u"
                words.dry_run = words.dry_run or letter == "n"
                words.interactive = words.interactive or letter in "epi"
        k += 1
    return words


def _add_stages_all(words):
    """Whether `git add` stages every change: `-A` alone or in a bundle, `--all` or a prefix git reads as it, or a
    pathspec that covers the whole tree."""
    return words.all or any(_whole_tree(path) for path in words.paths)


def _add_updates_all(words):
    """Whether `git add` updates every tracked file: `-u` or `--update` with no pathspec and no
    `--pathspec-from-file`."""
    return words.update and not words.from_file and not words.paths


def _amends_all(options, paths):
    """Whether the `git commit --amend` options and paths take the whole index: a pathspec that covers the whole tree,
    or no pathspec without `--only` and without `--pathspec-from-file`."""
    if paths and any(_whole_tree(p) for p in paths):
        return True
    return not paths and not options & {"--only", "o", "--pathspec-from-file"}


def _directory_unknown(command, text):
    """Whether the directory a git command acts on may differ from the one the checks read: a wrapper that moves it
    (`env -C`, `direnv exec <dir>`), a `pushd`, or a `GIT_DIR` or `GIT_WORK_TREE` setting in the call."""
    if DIRECTORY_SETTINGS.search(text):
        return True
    lead = command.full[:len(command.full) - len(command.invocation)]
    for k, word in enumerate(lead):
        if word == "env" and any(w in ("-C", "--chdir") or w.startswith(("-C", "--chdir=")) for w in lead[k + 1:]):
            return True
        if word == "direnv" and lead[k + 1:k + 2] == ["exec"] and lead[k + 2:k + 3] not in ([], ["."], ["./"]):
            return True
    return False


def _in_shared_checkout(git, directory, deadline, unknown):
    repository = _repository_directory(git, directory)
    return not unknown and repository is not None and is_shared_checkout(repository, deadline)


def _private_checkout(git, certain, deadline, unknown):
    """The kind private_checkout gives for the checkout whose index the command changes, or None when the command names
    another work tree or its directory is not certain."""
    repository = _repository_directory(git, certain)
    if unknown or repository is None or any(option == "--work-tree" for option, _ in git.options):
        return None
    return private_checkout(repository, deadline)


def _concludes_sequencer(directory, deadline):
    """Whether the repository at directory has a merge, cherry-pick or revert waiting for its commit, or None when git
    cannot read it."""
    git_dir = directory and git_output(directory, "rev-parse", "--path-format=absolute", "--git-dir", deadline=deadline)
    if not git_dir:
        return None
    return any(os.path.exists(os.path.join(git_dir, name)) for name in SEQUENCER_HEADS)


def _repository_directory(git, directory):
    """The directory to ask git about: the `--git-dir` the command names, against the directory it runs in."""
    named = [value for option, value in git.options if option == "--git-dir" and value]
    return os.path.join(directory, named[-1]) if named and directory else directory


def _index_reason(git, directory, certain, deadline, after_head_move, unknown):
    verb = git.args[:1]
    if verb in (["add"], ["stage"]):
        words = _add_words(git.args[1:])
        if words.dry_run and not words.interactive:
            return None
        if _add_stages_all(words):
            return None if _private_checkout(git, certain, deadline, unknown) == "scratch" else STAGE_ALL_REASON
        if _add_updates_all(words) and _in_shared_checkout(git, directory, deadline, unknown):
            return UPDATE_ALL_REASON
        return None
    if verb != ["commit"]:
        return None
    options, paths = _commit_words(git.args[1:])
    if options & {"--dry-run", "--short", "--porcelain", "--long"}:
        return None
    if options & {"--all", "a"}:
        return COMMIT_ALL_REASON
    if options & {"--include", "i"}:
        return PATHSPEC_REASON
    if "--amend" in options:
        return AMEND_REASON if _amends_all(options, paths) and _in_shared_checkout(git, directory, deadline, unknown) \
            else None
    if "--pathspec-from-file" in options:
        return None
    if paths and not any(_whole_tree(p) for p in paths):
        return None
    if not paths and _private_checkout(git, certain, deadline, unknown):
        return None
    if paths is not None:
        return PATHSPEC_REASON
    concludes = _concludes_sequencer(_repository_directory(git, directory), deadline)
    if concludes is None:
        return UNREADABLE_REASON
    if not concludes:
        return PATHSPEC_REASON
    return CHAINED_SEQUENCER_REASON if after_head_move else None


def _index_call_reason(call):
    """The reason to refuse a `git add` or `git commit` of the call, reading each top-level command's directory with
    its variables resolved."""
    resolved = {command.span: command for command in call.top_level if command.git}
    head_moved, seen = False, set()
    for command in call.commands:
        if not command.git or command.span in seen:
            continue
        seen.add(command.span)
        own = resolved.get(command.span, command)
        unknown = _directory_unknown(command, call.command)
        certain = call.certain_directory(own)
        if reason := _index_reason(command.git, own.git_directory, certain, call.deadline, head_moved, unknown):
            return reason
        head_moved = head_moved or command.git.args[:1] and command.git.args[0] in HEAD_MOVING_VERBS
    return None


def _git_reason(git):
    verb = git.args[:1]
    if verb and verb[0] in VERIFY_COMMANDS and (_overrides_hooks_path(git.options) or _skips_hooks(verb[0], git.args[1:])):
        return ("This skips the repository's git hooks, which the shared rules allow only when Omer asks. Run the "
                "command without `--no-verify`, `-n`, or a `core.hooksPath` override, and fix what the hook reports; "
                "in a fresh worktree run the repository's install first. If Omer asked for the skip, he runs it "
                "himself with `! git ...`.")
    if verb == ["push"] and (reason := _force_push_reason(git.args[1:])):
        return reason
    if verb == ["branch"] and _sets_upstream_without_branch(git.args[1:]):
        if any("--unset-upstream".startswith(arg.partition("=")[0]) for arg in git.args[1:] if arg.startswith("--unset")):
            return "Name the branch: `git branch --unset-upstream <branch>`."
        return "Name the branch: `git branch -u <upstream> <branch>`."
    return None


def _pushes_after_unchecked_commit(call):
    """Whether a `git push` follows a `git commit` in the call's own commands with a separator other than `&&` between
    them, so the push runs when the commit or its hook fails."""
    chained = None
    for command in call.top_level:
        if command.empty:
            continue
        verb = command.git.args[:1] if command.git else None
        if verb == ["push"] and chained is False:
            return True
        if verb and verb[0] in HEAD_MOVING_VERBS:
            chained = command.connector_after == "&&"
        elif chained is not None:
            # A pipe right after the commit hides its exit status; a later one sits inside the `&&` chain.
            chained = chained and command.connector_after in ("&&", "|")
    return False


def _gh_reason(args, call):
    group, verb, rest = _gh_words(args)
    if group == "pr" and verb == "merge" and shutil.which("pr-land"):
        return ("Merge with `pr-land <n>` from the main checkout: it waits for the checks, merges with "
                "squash, and removes the worktree and branches.")
    rest = [text for word in rest for text in (call.expand(word) if "$" in word else [word])]
    if ((group in ("pr", "issue") and verb == "edit" and _has_label(_option_values(rest, "add-label", None, EDIT_VALUES)))
            or (group == "pr" and verb == "create" and _has_label(_option_values(rest, "label", "l", CREATE_VALUES)))
            or (group == "api" and _writes_label_through_api(rest, call))):
        return ("The `automerge` label merges the PR through the merge controller. Land with `pr-land <n>`; "
                "Omer can add it himself with `!`.")
    return None


def _push_merge_reason(call):
    if _pushes_after_unchecked_commit(call):
        return COMMIT_THEN_PUSH_REASON
    for command in call.commands:
        if command.git:
            reason = _git_reason(command.git)
        elif command.program == "gh":
            reason = _gh_reason(command.args_full, call)
        else:
            continue
        if reason:
            return reason
    return None


FIXER_BRANCH = "fix/update-held-"
FIXER_PUSH_REASON = (
    "This branch belongs to a run of update-fixer, which checks the commit and pushes it itself. Commit the fix, write "
    "the report your brief describes with the first line `RESULT: ready`, and push nothing."
)


def _fixer_push_reason(call):
    for commands in (call.top_level, call.commands):
        for command in commands:
            if command.git and command.git.args[:1] == ["push"] and command.git_directory is not None:
                branch = git_output(command.git_directory, "symbolic-ref", "--quiet", "--short", "HEAD",
                                    deadline=call.deadline)
                if branch and branch.startswith(FIXER_BRANCH):
                    return FIXER_PUSH_REASON
    return None


def _default_branch(directory, deadline):
    head = git_output(directory, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD", deadline=deadline)
    if head and "/" in head:
        return head.split("/", 1)[1]
    main = git_output(directory, "rev-parse", "--verify", "--quiet", "refs/heads/main", deadline=deadline)
    return "main" if main is not None else "master"


def _moves_head(directory, sub, args, deadline):
    flags = {a for a in args if a.startswith("--")} | _short_letters(args, "bBcC")
    names = [a for a in args if not a.startswith("-") or a == "-"]
    if sub == "reset":
        return bool(flags & HARD_RESETS)
    if sub not in ("checkout", "switch"):
        return False
    if flags & MOVING:
        return True
    if sub == "checkout" and "--" in args:
        return False
    if not names:
        return sub == "switch"
    if names == [_default_branch(directory, deadline)]:
        return False
    if sub == "switch":
        return True
    # `git checkout <path>` restores a file; only a name that is a revision moves HEAD.
    return git_output(directory, "rev-parse", "--verify", "--quiet", f"{names[0]}^{{commit}}", deadline=deadline) is not None


def _main_checkout_reason(call):
    for commands in (call.top_level, call.commands):
        for command in commands:
            directory = command.git_directory
            if command.git and command.git.args and directory is not None \
                    and _moves_head(directory, command.git.args[0], command.git.args[1:], call.deadline) \
                    and is_shared_checkout(directory, call.deadline):
                return CHECKOUT_REASON
    return None


DISCARD_REASON = (
    "This is the repository's main checkout, which other sessions share, and this call throws away uncommitted work "
    "across the whole checkout, theirs included. Discard only the paths you changed, by name: `git restore -- "
    "<path>...`, `git clean -f -- <path>...` (`git clean -n` lists what it would remove), `git stash push -- "
    "<path>...`. Work that needs a clean tree belongs in your own worktree: `wt switch --create <type>/<slug> "
    "--no-cd`. Omer can still run it himself with the `!` prefix."
)
# The options of each discarding command that take the next word as their value, long and short, and its long options,
# which git also takes as an unambiguous prefix.
RESTORE_VALUES = ({"--source", "--pathspec-from-file", "--conflict"}, "s")
CHECKOUT_VALUES = ({"--pathspec-from-file", "--conflict"}, "bB")
CLEAN_VALUES = ({"--exclude"}, "e")
STASH_VALUES = ({"--message", "--pathspec-from-file"}, "m")
LONG_OPTIONS = {
    "restore": ("--source", "--patch", "--worktree", "--staged", "--quiet", "--progress", "--no-progress", "--ours",
                "--theirs", "--merge", "--conflict", "--ignore-unmerged", "--ignore-skip-worktree-bits",
                "--recurse-submodules", "--no-recurse-submodules", "--overlay", "--no-overlay",
                "--pathspec-from-file", "--pathspec-file-nul"),
    "checkout": ("--quiet", "--progress", "--no-progress", "--force", "--ours", "--theirs", "--track", "--no-track",
                 "--guess", "--no-guess", "--detach", "--orphan", "--merge", "--conflict", "--patch",
                 "--ignore-other-worktrees", "--overwrite-ignore", "--no-overwrite-ignore", "--recurse-submodules",
                 "--no-recurse-submodules", "--overlay", "--no-overlay", "--pathspec-from-file", "--pathspec-file-nul",
                 "--ignore-skip-worktree-bits"),
    "clean": ("--dry-run", "--force", "--interactive", "--quiet", "--exclude"),
    "stash": ("--patch", "--staged", "--keep-index", "--no-keep-index", "--include-untracked", "--only-untracked",
              "--all", "--quiet", "--message", "--pathspec-from-file", "--pathspec-file-nul"),
    "reset": ("--hard", "--soft", "--mixed", "--merge", "--keep", "--quiet", "--no-quiet", "--patch",
              "--recurse-submodules", "--no-recurse-submodules", "--pathspec-from-file", "--pathspec-file-nul",
              "--refresh", "--no-refresh"),
}
# The short letter of each long option whose `--no-` form the check reads in argument order.
NEGATABLE = {"--dry-run": "n", "--staged": "S", "--worktree": "W", "--force": "f", "--interactive": "i",
             "--patch": "p"}
# `git checkout` options that switch branches or detach HEAD; git takes no paths with them.
CHECKOUT_SWITCHES = {"b", "B", "--orphan", "--detach"}
HELP = {"h", "--help"}
GIT_LOCATION = re.compile(r"GIT_(?:DIR|WORK_TREE|COMMON_DIR)=")
DIRECTORY_STACK = {"pushd", "popd"}
SHORT_PATHSPEC_MAGIC = re.compile(r":([/!^]*):?")
LONG_PATHSPEC_MAGIC = re.compile(r":\(([^)]*)\)")


def _discard_words(verb, args):
    """The options of the words args after the git subcommand verb that are in effect, as long names (an unambiguous
    prefix read as the option) and short letters, and its other words: those before `--`, and those after it. A
    `--no-<option>` cancels an earlier `--<option>` or its short letter, and a later one sets it again."""
    long_values, short_values = {"restore": RESTORE_VALUES, "checkout": CHECKOUT_VALUES, "clean": CLEAN_VALUES,
                                 "stash": STASH_VALUES}.get(verb, ((), ""))
    known = LONG_OPTIONS.get(verb, ())
    options, before, k = set(), [], 0
    while k < len(args):
        word = args[k]
        k += 1
        if word == "--":
            return options, before, args[k:]
        if word.startswith("--"):
            name, equals, _ = word.partition("=")
            negated = name.startswith("--no-") and name not in known
            if negated:
                name = "--" + name[len("--no-"):]
            matches = [option for option in known if option.startswith(name)]
            name = name if name in known or len(matches) != 1 else matches[0]
            if negated:
                options.discard(name)
                options.discard(NEGATABLE.get(name))
            else:
                options.add(name)
                k += bool(name in long_values and not equals)
        elif word.startswith("-") and len(word) > 1:
            letters, _, takes_next = _short_bundle(word, short_values)
            options.update(letters)
            k += takes_next
        else:
            before.append(word)
    return options, before, None


def _resolves_to_root(spec, directory, top):
    """Whether the pathspec spec, given in directory, covers the checkout whose top folder is top: it names top
    itself after `.`, `..`, `:/` and trailing glob parts such as `*` are read. An exclusion (`:!x`) counts as
    covering it; the caller reads it together with the other pathspecs."""
    base, rest = directory, spec
    if spec.startswith(":"):
        long = LONG_PATHSPEC_MAGIC.match(spec)
        if long:
            words = {word.strip().split("=", 1)[0] for word in long.group(1).split(",")}
            top_magic, exclude, rest = "top" in words, "exclude" in words, spec[long.end():]
        else:
            short = SHORT_PATHSPEC_MAGIC.match(spec)
            marks = short.group(1)
            top_magic, exclude, rest = "/" in marks, "!" in marks or "^" in marks, spec[short.end():]
        if exclude:
            return True
        base = top if top_magic else directory
    parts = os.path.normpath(os.path.join(base, rest)).split(os.sep)
    while len(parts) > 1 and "*" in parts[-1] and set(parts[-1]) <= {"*", "?"}:
        parts.pop()
    try:
        return os.path.realpath(os.sep.join(parts) or os.sep) == os.path.realpath(top)
    except (ValueError, UnicodeError):
        return False


def _excludes(spec):
    return bool(re.match(r":(?:[/]*[!^]|\([^)]*\bexclude\b)", spec))


def _pathspecs_cover_root(specs, directory, deadline):
    """Whether the pathspecs, given in directory, reach the checkout's root: one names it, or every one is an
    exclusion. False when git cannot name the checkout's top folder, and for an empty pathspec, which git refuses."""
    top = "" in specs or git_output(directory, "rev-parse", "--show-toplevel", deadline=deadline)
    if not top or top is True:
        return False
    if all(_excludes(spec) for spec in specs):
        return True
    return any(not _excludes(spec) and _resolves_to_root(spec, directory, top) for spec in specs)


def _discarded_pathspecs(git):
    """The pathspecs whose uncommitted work the git command throws away, [] for one that discards everything whatever
    its pathspec (`git reset --hard`, `git stash` without one), and None for one that discards nothing, prints its
    help, asks before each removal (`git clean -i`) or names its paths in a file."""
    verb, args = (git.args[0], git.args[1:]) if git.args else ("", [])
    if verb not in LONG_OPTIONS:
        return None
    if verb == "stash" and args and not args[0].startswith("-"):
        if args[0] == "save":
            return None if _discard_words(verb, args[1:])[0] & HELP else []
        if args[0] != "push":
            return None
        args = args[1:]
    options, before, after = _discard_words(verb, args)
    if options & ({"--pathspec-from-file"} | HELP):
        return None
    if verb == "reset":
        return [] if "--hard" in options else None
    if verb == "clean":
        if options & {"--dry-run", "n", "--interactive", "i"}:
            return None
        return before + (after or []) or ["."]
    if verb == "stash":
        return before + (after or [])
    if verb == "restore":
        if options & {"--staged", "S"} and not options & {"--worktree", "W"}:
            return None
        return before + (after or []) or None
    if options & CHECKOUT_SWITCHES:
        return None
    if after is not None:
        return after or None
    # A first word that names a revision is no pathspec, and no revision name reaches the root, so it reads as a path.
    return before or None


def _commands_before(command, call):
    """The commands of the call that run before the git command, in the order of `call.commands`, which also holds the
    commands of a `bash -c` script in their order; every command when the git command is not found there."""
    ordered = call.commands
    at = next((k for k, other in enumerate(ordered) if other is command), None)
    if at is None:
        at = next((k for k, other in enumerate(ordered) if other.span == command.span and other.git
                   and other.git.args == command.git.args), len(ordered))
    return ordered[:at]


def _location_unknown(command, call):
    """Whether the folder the git command works in may differ from the one bash_call resolves: a `--git-dir` or
    `--work-tree` option, a GIT_DIR, GIT_WORK_TREE or GIT_COMMON_DIR assignment before the command or as a command of
    the call (`export` and its kin included), a wrapper that moves it (`env -C`, `direnv exec <dir>`), or a `pushd`
    or `popd` the call runs before it. Only parsed commands count, so a comment or a message that names one does not, and
    only commands before the git command, which cannot be moved by what runs after it."""
    if any(name in ("--git-dir", "--work-tree") for name, _ in command.git.options):
        return True
    lead = command.full[:len(command.full) - len(command.invocation)]
    if any(GIT_LOCATION.match(word) for word in lead) or _directory_unknown(command, ""):
        return True
    for other in _commands_before(command, call):
        if other.program in DIRECTORY_STACK:
            return True
        if (other.program in DECLARERS or not other.program) and any(GIT_LOCATION.match(w) for w in other.full):
            return True
    return False


def _discard_reason(call):
    """DISCARD_REASON when a git command of the call throws away uncommitted work across a shared main checkout."""
    for commands in (call.top_level, call.commands):
        for command in commands:
            directory = command.git_directory if command.git else None
            if directory is None or not command.git.args or call.time_left() <= 0 \
                    or _location_unknown(command, call):
                continue
            specs = _discarded_pathspecs(command.git)
            if specs is None:
                continue
            if (not specs or _pathspecs_cover_root(specs, directory, call.deadline)) \
                    and is_shared_checkout(directory, call.deadline):
                return DISCARD_REASON
    return None


def _worktree_path(args):
    """The path argument of the `git worktree add` words args, which start at the git subcommand, or None when args
    is another git command."""
    if args[:2] != ["worktree", "add"]:
        return None
    k = 2
    while k < len(args):
        arg = args[k]
        if arg == "--":
            return args[k + 1] if k + 1 < len(args) else None
        if arg in ADD_VALUE_OPTIONS or (arg[:1] == "-" and arg[1:2] != "-" and _short_bundle(arg, "bB")[2]):
            k += 2
        elif arg.startswith("-"):
            k += 1
        else:
            return arg
    return None


def _outside(path, cwd):
    if path.startswith(("$HOME/", "${HOME}/")):
        path = os.path.expanduser("~") + path[path.index("/"):]
    path = os.path.expanduser(path)
    if "$" in path or "`" in path:
        return False
    full = os.path.normpath(os.path.join(cwd, path))
    return not full.startswith(WORKTREE_ROOT + os.sep)


def _worktree_reason(call):
    if "worktree" not in call.command:
        return None
    for command in call.commands:
        path = _worktree_path(command.git.args) if command.git else None
        if path and _outside(path, call.cwd):
            return WORKTREE_REASON
    return None


def _post_letters(group, verb):
    """The short options of a gh command that posts text that take a value."""
    values = {"release": RELEASE_VALUES, "discussion": DISCUSSION_VALUES, "gist": GIST_VALUES}.get(group)
    return (values or POST_VALUES[verb]) + "R"


def _body_names(group, verb, rest):
    """The file names that the gh words rest give for the text of a post, `-` for stdin."""
    if group == "api":
        fields = _option_values(rest, "field", "F", API_VALUES)
        return _option_values(rest, "input", None, API_VALUES) + [f.partition("=@")[2] for f in fields if "=@" in f]
    if group == "gist":
        return _option_values(rest, "add", "a", GIST_VALUES) + [word for word in rest if word == "-" or word[:1] != "-"]
    if group in ("discussion", "release") or (group in ("pr", "issue") and verb in POST_VALUES):
        name = "notes-file" if group == "release" else "body-file"
        names = _option_values(rest, name, "F", _post_letters(group, verb))
        # The template of `gh issue create` is a name, and that of `gh pr create` a file.
        return names + _option_values(rest, "template", "T", CREATE_VALUES + "R") if (group, verb) == ("pr", "create") else names
    return []


def _body_files(call):
    files = []
    for command in call.commands:
        if command.program != "gh":
            continue
        group, verb, rest = _gh_words(command.args_full)
        rest = [text for word in rest for text in (call.expand(word) if "$" in word else [word])]
        files += [path for name in _body_names(group, verb, rest) if name != "-" for path in call.existing_files(name)]
    return files


def _without_mktemp_templates(call):
    text, kept, last = call.command, [], 0
    for command in sorted((c for c in call.commands if c.program == "mktemp"), key=lambda c: c.span):
        start, end = command.span
        if start < last:
            continue
        kept += [text[last:start], MKTEMP_TEMPLATE.sub("", text[start:end])]
        last = end
    return "".join(kept) + text[last:]


def _placeholder_reason(call):
    if not POSTING.search(call.command):
        return None
    texts = [_without_mktemp_templates(call)]
    texts += [call.read(path, PLACEHOLDER_CAP) for path in _body_files(call)]
    for text in texts:
        match = PLACEHOLDER.search(text)
        if match:
            return (f"GitHub post text holds a placeholder ({match.group(0)!r}). "
                    "Replace it with the real value before posting.")
    return None


def _api_endpoint(rest):
    """The endpoint of the `gh api` words rest, or "" without one."""
    k = 0
    while k < len(rest):
        word = rest[k]
        if word.startswith("--"):
            k += word in API_VALUE_OPTIONS
        elif word.startswith("-"):
            k += _short_bundle(word, API_VALUES)[2]
        else:
            return word
        k += 1
    return ""


@dataclasses.dataclass
class Post:
    """A gh command that publishes text: its words without that text, the files it names as the text, and the other
    files the text can come from. Its command has the uncut words, and its place is the reading of the same command that
    knows the directory it runs in."""
    command: object
    place: object
    group: str
    verb: str
    rest: list
    bodies: list
    sources: list


def _feeds_token(command):
    """Whether the command runs in the `$(...)` of a setting of a GitHub token."""
    needle, taker = unquoted(" ".join(command.invocation)), command.taker
    return taker is not None and any(TOKEN_SETTING.match(word) and needle in unquoted(word) for word in taker.full)


def _without_text(verb, rest, letters):
    """The gh words rest without the values of TEXT_OPTIONS, which can look like an option or like the URL of another
    post. letters are the short options of the command that take a value."""
    options = TEXT_OPTIONS - {"--comment"} if verb == "review" else TEXT_OPTIONS
    words, k = [], 0
    while k < len(rest):
        word, k = rest[k], k + 1
        if word.startswith("--"):
            name, equals, _ = word.partition("=")
            if name in options:
                k += not equals
                continue
            words.append(word)
        elif word.startswith("-") and len(word) > 1:
            bundle, value, takes_next = _short_bundle(word, letters)
            if value is not None and bundle[-1] in TEXT_LETTERS:
                k += takes_next
                continue
            words += [word, *rest[k:k + takes_next]]
            k += takes_next
        else:
            words.append(word)
    return words


def _certain_directory(command, call):
    """The directory the command certainly runs in, or None."""
    return None if _directory_unknown(command, call.command) else call.certain_directory(command)


def _named_body(place, name, call, wide):
    """The files that the body file name of the gh command at place can be: the one in the directory it certainly runs
    in when that holds it, and otherwise one in any directory the call works in."""
    if directory := _certain_directory(place, call):
        paths = [os.path.join(directory, os.path.expanduser(text)) for text in call.expand(name)]
        if paths and all(os.path.isfile(path) for path in paths):
            return paths
    return wide.existing_files(name)


def _post_files(command, place, group, verb, rest, call, wide):
    """The files the post names as its text, and whether the text can come from any other file the call names."""
    names = _body_names(group, verb, rest)
    if "-" in names:
        names = names + [target for sign, target in command.reads if sign == "<"]
    bodies = [path for name in names if name != "-" for path in _named_body(place, name, call, wide)]
    computed = group == "gist" or any(name == "-" or name.startswith("/dev/") for name in names) \
        or any(mark in word for word in command.args_full for mark in ("$", "`", "<("))
    return bodies, computed


def _named_files(wide):
    """The files the commands name, except in the setting of a GitHub token."""
    return [path for command in wide.commands if not _feeds_token(command) for path in wide.named_files(command)]


def _posts(call):
    posts, wide, named = [], None, None
    own = {command.span: command for command in call.top_level if command.program == "gh"}
    for command in call.commands:
        # A gh whose runner is another gh is a second reading of that one.
        if command.program != "gh" or (command.runner is not command and command.runner.program == "gh"):
            continue
        place = own.get(command.span, command)
        group, verb, rest = _gh_words(command.args_full)
        if group == "api":
            if not _api_request(rest)[2] or RENDER_PATH.fullmatch(_api_endpoint(rest)):
                continue
        elif verb not in TEXT_POSTS.get(group, ()):
            continue
        else:
            rest = _without_text(verb, rest, _post_letters(group, verb))
        wide = wide or call.with_environment()
        bodies, computed = _post_files(command, place, group, verb, rest, call, wide)
        if computed and named is None:
            named = _named_files(wide)
        sources = named if computed else []
        if group == "api" and _api_endpoint(rest).lstrip("/") == "graphql":
            texts = [call.command, *(call.read(path, PLACEHOLDER_CAP) for path in [*bodies, *sources])]
            if not any(re.search(r"\bmutation\b", text) for text in texts):
                continue
        posts.append(Post(command, place, group, verb, rest, bodies, sources))
    return posts


def _check_texts(texts, deadline):
    """What public-text-check finds in the (place, text) pairs, as "<kind> in <place>, line <n>" strings, and why it
    could not check them, or None."""
    starts, line = [], 1
    for place, text in texts:
        starts.append((line, place))
        line += text.count("\n") + 1
    timeout = min(TEXT_CHECK_SECONDS, deadline - time.monotonic())
    if timeout <= 0:
        return [], "no time was left"
    try:
        p = subprocess.run([TEXT_CHECK], input="\n".join(text for _, text in texts).encode("utf-8", "replace"),
                           capture_output=True, timeout=timeout, check=False)
    except subprocess.TimeoutExpired:
        return [], "it ran out of time"
    except OSError as error:
        return [], error.strerror
    hits = []
    for kind, number in TEXT_HIT.findall(p.stdout.decode("utf-8", "replace")):
        start, place = next((entry for entry in reversed(starts) if entry[0] <= int(number)), starts[0])
        hits.append(f"{kind} in {place}, line {int(number) - start + 1}")
    if p.returncode == 0 or (p.returncode == 1 and hits):
        return list(dict.fromkeys(hits)), None
    return [], f"it exited {p.returncode}"


def _named_repositories(post, call):
    """The repositories that the words of the post name, None for a name they compute, and whether one of them is
    certainly the target. A URL can be the value of the option before it, as in `--parent <url>`. A computed issue or
    pull request can be a URL, so without `--repo` it names an unknown repository; a release argument is a tag or a file."""
    if post.group == "api":
        endpoint = _api_endpoint(post.rest)
        start = API_REPOSITORY.match(endpoint)
        texts = [start[0]] if start and "$" not in start[0] and "`" not in start[0] else [text or "" for text in call.values(endpoint)]
        found = [match and match.groups() for match in map(API_REPOSITORY.match, texts)]
        named = [names and "/".join(names) for names in found if names not in (("{owner}", "{repo}"), (":owner", ":repo"))]
        return named, bool(named)
    letters = _post_letters(post.group, post.verb)
    options = _option_values(post.rest, "repo", "R", letters)
    named = [name for word in options for name in call.values(word)]
    certain = bool(named)
    for before, word in zip(["", *post.rest], post.rest):
        value = _takes_next(before, letters)
        for text in [word] if POST_URL.fullmatch(word) else call.values(word):
            match = POST_URL.fullmatch(text or "")
            if match:
                named += call.values(match[1])
                certain = certain or not value
            elif text is None and not value and not options and post.group != "release" and not word.startswith("-"):
                named.append(None)
                certain = True
    return named, certain


def _takes_next(option, letters):
    """Whether the word after option can be its value: it can for a short option in letters and for a long one that is
    not in FLAG_OPTIONS, but not for the `--` that ends the options."""
    if option.startswith("--"):
        return option != "--" and "=" not in option and option not in FLAG_OPTIONS
    return option.startswith("-") and _short_bundle(option, letters)[2]


def _repositories(post, call):
    """The repositories the post can go to, as `gh repo view` names them: "" for the one of the command's directory, and
    None for one the words do not show."""
    named, certain = _named_repositories(post, call)
    if certain:
        return named
    lead = post.command.full[:len(post.command.full) - len(post.command.invocation)]
    prefix = [word.partition("=")[2] for word in lead if word.startswith("GH_REPO=")]
    if prefix:
        return [*named, *call.values(prefix[-1])]
    own = os.environ.get("GH_REPO", "")
    if "GH_REPO" in call.command:
        # Another command of the call can set or unset it for the post, or for itself alone.
        return [*named, *call.values("$GH_REPO"), own, ""]
    return [*named, own]


def _visibility(name, directory, deadline):
    timeout = min(LOOKUP_SECONDS, deadline - time.monotonic())
    if name is None or directory is None or timeout <= 0 or (name and not REPOSITORY_NAME.fullmatch(name)):
        return None
    try:
        p = subprocess.run(["gh", "repo", "view", *([name] if name else []), "--json", "visibility", "--jq", ".visibility"],
                           cwd=directory, capture_output=True, text=True, timeout=timeout, check=False)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return None
    return p.stdout.strip() if p.returncode == 0 else None


def _exposure(posts, call):
    """Why the posts may be public, as a sentence, or None when each goes to a private repository."""
    known = {}
    for post in posts:
        if post.group == "gist":
            return "A gist is public to anyone with its link."
        for name in _repositories(post, call):
            directory = call.cwd if name else _certain_directory(post.place, call)
            if (name, directory) not in known:
                known[name, directory] = _visibility(name, directory, call.deadline)
            visibility = known[name, directory]
            if visibility != "PRIVATE":
                if visibility:
                    return f"{name or 'The repository it goes to'} is {visibility.lower()}."
                return ("The hook could not tell whether the repository it goes to is private; when it is, write its name "
                        "out, as in `-R <owner>/<repo>`.")
    return None


def _post_texts(posts, call):
    """The (place, text) pairs to check for the posts, or None when they are longer than TEXT_CAP. A file with a NUL byte
    that no post names as its text is mostly a program, an image or a release asset, which would take the check past its
    time limit, so only the smallest of them count, up to PLACEHOLDER_CAP together."""
    bodies = {path for post in posts for path in post.bodies}
    texts, binaries = [("the command", call.command)], []
    for path in dict.fromkeys(path for post in posts for path in [*post.bodies, *post.sources]):
        text = call.read(path, PLACEHOLDER_CAP)
        place = os.path.relpath(path, call.cwd) if path.startswith(call.cwd + os.sep) else path
        (binaries if "\0" in text and path not in bodies else texts).append((place, text))
    room = TEXT_CAP - sum(len(text) for _, text in texts)
    if room < 0:
        return None
    room = min(room, PLACEHOLDER_CAP)
    for place, text in sorted(binaries, key=lambda pair: len(pair[1])):
        if len(text) <= room:
            texts.append((place, text))
            room -= len(text)
    return texts


def _public_post_reason(call):
    if "gh" not in call.command or not shutil.which(TEXT_CHECK):
        return None
    posts = _posts(call)
    if not posts:
        return None
    texts = _post_texts(posts, call)
    hits, failure = _check_texts(texts, call.deadline) if texts else ([], "it names too much text")
    if not hits and not failure:
        return None
    exposure = _exposure(posts, call)
    if exposure is None:
        return None
    if failure:
        return (f"`{TEXT_CHECK}` could not check this GitHub post: {failure}. {exposure} Run `{TEXT_CHECK} <file>` on the "
                "text to see why, and post after it exits 0.")
    return (f"This GitHub post would publish a value that must stay private: {'; '.join(hits[:5])}. {exposure} Put a "
            "placeholder such as `<lan-ip>`, `<tailnet-name>` or `<token>` in its place. When the value is not part of "
            "the post, run the post in a call of its own.")


CHECKS = (_placeholder_reason, _push_merge_reason, _fixer_push_reason, _index_call_reason, _main_checkout_reason,
          _discard_reason, _worktree_reason, _public_post_reason)
