"""Checks that keep secret values out of a call's output, where the agent's transcript and the model's input keep them.

Three `infisical` forms print every value of a folder: `secrets` with no subcommand (a listing), `export` without a file
to write, and `run` around a bare `env` or `printenv`. Each is read the same way under `infisical sm`, the command group that
holds them too. The global and per-command flags that take a value (`infisical help`, `infisical help secrets`, CLI
0.44) are skipped with their value, so a flag value such as `--env get` is never read as a subcommand.

- A listing passes only when its output goes through a pipe straight into a `jq` whose filter reads `secretKey`, never
  names `secretValue`, does not end in a step that prints whole records (`.`, `.[]`, `.[0]`, `select(...)`), and does not
  print the record beside the names (`.secretKey, .`), unless an earlier step keeps the names only. This stops a listing written by mistake; a filter built to print
  values, such as one that ends in `tojson`, passes. `infisical secrets get` prints only the values it names and passes.
- An export passes only with `--output-file` (`-o`) set to a path outside `/dev` and `/proc`, and without `--template`,
  which renders to stdout even when an output file is set. A `>` redirection does not count, because bash_call reads
  `2>` and `>/dev/stdout` as file writes.
- `-h`, `--help`, `-v` and `--version` pass.

A command that `bash -c` runs, or one inside a `{ ...; }` group, is checked without its pipe, so a safe listing there is
refused too. A call that does not parse is let through.

`secretspec get`, `secretspec export` and `secretspec serve` print values, `secretspec delete --all` removes every value of a
profile, and `secretspec run` around a bare `env` or `printenv` prints every injected value. `secretspec run` masks
nothing before 0.22, and `get`, `export` and `serve` mask nothing in any version; `export --format gha` prints the
values in its `::add-mask::` lines. SecretSpec's flags that take a value (`secretspec <verb> --help`, 0.21 and 0.22; check
the list at each release) are skipped with their value, so `secretspec --reason get run` is a `run`; words after `--`
belong to the child.

- A value-printing command is refused when its standard output reaches the transcript, and passes when it does not. A
  redirection of its output, or of a group around it, to a file ends the flow safely, `/dev/null` included. A target
  that is a descriptor number, `>(...)`, or a path under `/dev` or `/proc` after the path is made absolute and the
  variables the call assigns are expanded, reaches the terminal; a variable with no known value passes. `2>file`
  redirects only the error output.
- With no redirection, the value flows into the stages of the pipe after the command or after a group around it. A
  stage that redirects its output to a file ends the flow safely. A stage of PASS_THROUGH, the programs that print their
  input, passes it on, and the last one that does not redirect refuses; a `tee` that writes to a terminal path or to
  `>(...)` refuses wherever it stands. A stage of CONSUMERS ends the flow safely: `ssh` with a remote command, `gh`,
  `secretspec`, a hash or count program, and a few more. Any other stage, such as a shell, an interpreter, a `while`
  loop or an unknown program, refuses.
- Inside `$(...)` or backticks the pipe does not decide, because what it prints becomes the substitution, and the
  command that takes the substitution does. An assignment, an environment prefix and an argument of a program outside
  PASS_THROUGH, `echo` and `printf` pass. An argument of a PASS_THROUGH program is refused, because its error text
  quotes the value. An argument of `echo` or `printf`, a here-string, and a `<(...)` operand of such a program print
  the value on, so they are judged by where that program's output goes. `for v in $(...)` and `eval echo $(...)` are not
  read, and a value that a variable holds is not followed to the command that prints the variable.
- A command that `bash -c`, `sh -c`, `ssh`, `eval` of plain text, `find -exec`, `env -S`, `flock -c`, `su -c` or a similar runner
  starts is read as a script, which has no pipe to follow: it passes only with its own redirection of standard output to
  a file, or with that of the runner.
- `run` passes except around `env` or `printenv` with no variable name; an `env` option's operand, `--help` and
  `--version` are not names. `delete` passes except with `--all`.
- `-h`, `--help`, `-V` and `--version` pass.

`sops -d`, `sops --decrypt` and `sops decrypt` print the decrypted file, also when `admin-key.sh run` or `run-shared`
starts sops. Such a call passes when its output does not reach the transcript: `--output` or `--in-place`, a
redirection of its output (or of a group around it) to a file, `/dev/null` or a file under `/dev/shm` (`>&` names a
file only with a literal operand that is no descriptor number, move or close), or a pipe
straight into a program that only counts or hashes (COUNTERS, with only their plain options). Only the flags sops
honours count: in the `-d` form those before the file name, in the `decrypt` form those after the subcommand, and
`--in-place=false` is no in-place write. Like the Infisical listing, any other pipe stage, a `$(...)` that captures the
output without such a pipe, and a script that `bash -c` or `ssh` runs without a redirection to a file (also one whose
own pipe hashes, which the check cannot see), are refused. A call with `--extract` passes, although it prints the one
value it names. `exec-env`, `exec-file`, editing, encryption, `updatekeys` and the other subcommands pass, and so do
`-h`, `--help`, `-v` and `--version`.
"""
import os
import re

from bash_segments import stdout_targets

GROUP = "sm"
SUBCOMMANDS = {"agent-proxy", "delete", "folders", "generate-example-env", "get", "set"}
FLAGS_WITHOUT_VALUE = {
    "--expand", "--help", "--include-imports", "--plain", "--recursive", "--secret-overriding", "--silent",
    "--telemetry", "--version", "--watch", "-h", "-v",
}
HELP = {"-h", "--help", "-v", "--version"}
OUTPUT_FILE = {"-o", "--output-file"}
COMMAND = {"-c", "--command"}
DEVICES = ("/dev/", "/proc/")
ENVIRONMENT_DUMPS = {"env", "printenv"}
ENV_OPTIONS_WITH_VALUE = {"-u", "--unset", "-C", "--chdir", "-a", "--argv0", "-P"}
ENV_SPLIT_STRING = ("-S", "--split-string")
ENV_INFORMATION = {"--help", "--version"}
SECRETSPEC_FLAGS_WITH_VALUE = {
    "-f", "--file", "-p", "--provider", "-P", "--profile", "--reason", "--caller", "--caller-version", "--caller-operation",
    "--caller-resource", "-S", "--scope", "--format", "--from-file", "--config-env",
}
SECRETSPEC_HELP = {"-h", "--help", "-V", "--version"}
VALUE_PRINTERS = {"get", "export", "serve"}
PASS_THROUGH = {
    "cat", "tee", "head", "tail", "less", "more", "tr", "sed", "awk", "grep", "cut", "sort", "uniq", "nl", "rev", "fold",
    "base64", "xxd", "od", "hexdump", "strings", "jq", "yq", "tac", "column", "paste", "fmt", "pr", "dd", "bat", "sponge",
    "xargs",
}
CONSUMERS = {
    "gh", "secretspec", "wc", "sha256sum", "sha1sum", "md5sum", "cksum", "age", "age-keygen", "openssl", "curl", "sops",
    "install", "cmp",
}
OUTPUT_WRITERS = {"echo", "printf"}
NULL_DEVICE = "/dev/null"
JQ_OPTIONS_WITH_TWO_VALUES = {"--arg", "--argjson", "--slurpfile", "--rawfile"}
JQ_OPTIONS_WITH_ONE_VALUE = {"--indent", "-L", "--library-path"}
JQ_FILTER_FROM_FILE = {"-f", "--from-file"}
WHOLE_RECORD = re.compile(r"\s*(?:\.|\.\[\d*\]\??|select\(.*\))\s*")
RECORD_BESIDE = re.compile(r",\s*\.\s*(?:$|[,)\]|])")
NAMES_STEP = re.compile(r"\s*\[?\s*(?:\.\[\]\??)?\.secretKey\s*")
LISTING_REASON = (
    "`infisical secrets` without a subcommand prints every value in the folder. List the names only: "
    "`infisical secrets --path <path> -o json --silent | jq -r '.[]?.secretKey'`. Write one value to a 0600 file with "
    "`(umask 077; infisical secrets get <NAME> --path <path> --plain --silent > <file>)`."
)
EXPORT_REASON = (
    "`infisical export` prints every value in the folder unless it writes a file. Write it to a 0600 file: "
    "`(umask 077; infisical export --path <path> --format dotenv --output-file <file>)`, without `--template`."
)
RUN_REASON = (
    "`infisical run` around `env` or `printenv` prints every injected value. Run the program that needs the values: "
    "`infisical run --path <path> -- <program>`."
)


def _flag_value(args, k):
    """The value of the flag at args[k], or None when it takes none or carries it after `=`."""
    arg = args[k]
    if "=" in arg or arg in FLAGS_WITHOUT_VALUE or k + 1 >= len(args):
        return None
    return args[k + 1]


def _read(args):
    """The positional words of an `infisical` command, up to `--`, each flag with its value, and the words after `--`."""
    positional, flags, k = [], {}, 0
    while k < len(args) and args[k] != "--":
        arg = args[k]
        if not arg.startswith("-"):
            positional.append(arg)
            k += 1
            continue
        name, _, inline = arg.partition("=")
        value = inline or _flag_value(args, k)
        flags[name] = value
        k += 1 if inline or value is None else 2
    return positional, flags, args[k + 1:]


def _jq_filter(args):
    """The filter a `jq` call runs, or None when it reads it from a file."""
    k = 0
    while k < len(args):
        arg = args[k]
        if arg in JQ_FILTER_FROM_FILE:
            return None
        if arg in JQ_OPTIONS_WITH_TWO_VALUES:
            k += 3
        elif arg in JQ_OPTIONS_WITH_ONE_VALUE:
            k += 2
        elif arg.startswith("-"):
            k += 1
        else:
            return arg
    return None


def _steps(jq_filter):
    """The filter split at each `|` outside brackets and strings."""
    steps, depth, quoted, start = [], 0, False, 0
    for k, char in enumerate(jq_filter):
        if char == '"' and (k == 0 or jq_filter[k - 1] != "\\"):
            quoted = not quoted
        elif not quoted and char in "([{":
            depth += 1
        elif not quoted and char in ")]}":
            depth -= 1
        elif not quoted and depth == 0 and char == "|":
            steps.append(jq_filter[start:k])
            start = k + 1
    return [*steps, jq_filter[start:]]


def _names_only(command):
    stage = command.next_stage
    if stage is None or stage.program != "jq":
        return False
    jq_filter = _jq_filter(stage.args_full)
    if jq_filter is None or "secretKey" not in jq_filter or "secretValue" in jq_filter:
        return False
    steps = _steps(jq_filter)
    if any(NAMES_STEP.fullmatch(step) for step in steps):
        return True
    return WHOLE_RECORD.fullmatch(steps[-1]) is None and RECORD_BESIDE.search(jq_filter) is None


def _writes_export(flags):
    target = next((flags[name] for name in OUTPUT_FILE if flags.get(name)), None)
    return target is not None and not target.startswith(DEVICES) and "--template" not in flags


def _dumps_environment(flags, program_args):
    """Whether the program `run` starts prints the whole environment: `printenv` with no name, or `env` that sets
    variables and starts no program. The operand of an `env` option, `--help`, `--version` and `-S` are not names."""
    command = next((flags[name] for name in COMMAND if flags.get(name)), None)
    words = command.split() if command else program_args
    if not words or words[0].rsplit("/", 1)[-1] not in ENVIRONMENT_DUMPS:
        return False
    k = 1
    while k < len(words):
        word = words[k]
        if word in ENV_INFORMATION or word.startswith(ENV_SPLIT_STRING):
            return False
        if word in ENV_OPTIONS_WITH_VALUE:
            k += 2
        elif word.startswith("-") or "=" in word:
            k += 1
        else:
            return False
    return True


def _infisical_reason(call):
    for command in call.commands:
        if command.program != "infisical":
            continue
        positional, flags, program_args = _read(command.args_full)
        if HELP & flags.keys():
            continue
        if positional[:1] == [GROUP]:
            positional = positional[1:]
        verb, subcommand = (positional + ["", ""])[:2]
        if verb == "secrets" and subcommand not in SUBCOMMANDS and not _names_only(command):
            return LISTING_REASON
        if verb == "export" and not _writes_export(flags):
            return EXPORT_REASON
        if verb == "run" and _dumps_environment(flags, program_args):
            return RUN_REASON
    return None


SECRETSPEC_VALUE_REASON = (
    "`secretspec get`, `export` and `serve` print the value, and the transcript keeps it. Capture it, write it to a 0600 "
    "file, or pipe it into the program that needs it: `value=$(secretspec get <NAME> --profile <profile> --reason \"<why>\")`, "
    "`(umask 077; secretspec get <NAME> --profile <profile> > <file>)`, `secretspec get <NAME> --profile <profile> | "
    "<consumer>` with `ssh <host> <command>`, `gh` or `secretspec set` as the consumer. A program that needs the value runs "
    "under `secretspec run --profile <profile> -- <program>`. Inside `bash -c` or `ssh`, write the value to a file in the same "
    "command."
)
SECRETSPEC_RUN_REASON = (
    "`secretspec run` around `env` or `printenv` prints every injected value. Run the program that needs the values: "
    "`secretspec run --profile <profile> -- <program>`."
)
SECRETSPEC_DELETE_REASON = (
    "`secretspec delete --all` removes every stored value of the profile. Name each secret to delete: "
    "`secretspec delete <NAME> --profile <profile> --reason \"<why>\"`."
)


def _secretspec_read(args):
    """The positional words of a `secretspec` command up to `--`, its flag names, and the words after `--`."""
    positional, flags, k = [], set(), 0
    while k < len(args) and args[k] != "--":
        arg = args[k]
        k += 1
        if not arg.startswith("-"):
            positional.append(arg)
            continue
        name = arg.partition("=")[0]
        flags.add(name)
        if name == arg and name in SECRETSPEC_FLAGS_WITH_VALUE:
            k += 1
    return positional, flags, args[k + 1:]


def _terminal(call, target):
    """Whether a redirection target is the terminal: a descriptor number, `>(...)`, or a path under `/dev` or `/proc`
    other than `/dev/null` after it is made absolute and the variables the call assigns are expanded."""
    if target.isdigit() or target.startswith(">("):
        return True
    try:
        for name in call.expand(target):
            path = "/" + os.path.normpath(os.path.join(call.cwd, os.path.expanduser(name))).lstrip("/")
            if path.startswith(DEVICES) and path != NULL_DEVICE:
                return True
    except ValueError:  # a NUL byte or a lone surrogate, which no path holds
        return False
    return False


def _duplicate(command):
    """Whether command only repeats the reading of another command: the same words read again for their runner, or the
    substitution of an `eval` whose other words hold no script."""
    runner = command.runner
    if runner is command:
        return False
    if runner.program == "eval":
        return not any("$(" not in word and "`" not in word and "secretspec" in word for word in runner.args_full)
    return runner.program == "secretspec"


def _consumes(stage):
    """Whether the stage ends the flow of its input: it keeps, counts or hashes it, or sends it on."""
    parts = stage.ssh
    if parts is not None:
        return bool(parts[2])
    if stage.program == "grep":
        return any(arg in ("-q", "--quiet") or (arg[:1] == "-" and arg[1:2] != "-" and "q" in arg) for arg in stage.args_full)
    return stage.program in CONSUMERS


def _flows_to_terminal(call, stage):
    """Whether the value that flows into the pipe stage reaches the terminal."""
    while stage is not None:
        if stage.program == "tee" and any(_terminal(call, arg) for arg in stage.args_full if arg[:1] != "-"):
            return True
        targets, following = stage.sink
        if targets:
            return _terminal(call, targets[-1])
        if _consumes(stage):
            return False
        if stage.program not in PASS_THROUGH or following is None:
            return True
        stage = following
    return False


def _prints(call, command):
    """Whether the standard output of command, which carries a value or holds what carries one, reaches the terminal."""
    if command.stdout_redirects:
        return _terminal(call, command.stdout_redirects[-1])
    if command.runner is not command:
        targets = command.runner.sink[0]
        return _terminal(call, targets[-1]) if targets else True
    taker = command.taker
    if taker is None:
        targets, stage = command.sink
        if targets:
            return _terminal(call, targets[-1])
        return stage is None or _flows_to_terminal(call, stage)
    kind = taker.takes(command)
    if kind == "prefix":
        return False
    if kind == "argument" and taker.program in PASS_THROUGH:
        return True
    if taker.program in OUTPUT_WRITERS or (kind != "argument" and taker.program in PASS_THROUGH):
        return _prints(call, taker)
    return False


def _secretspec_reason(call):
    for command in call.commands:
        if call.time_left() <= 0:
            return None
        if command.program != "secretspec" or _duplicate(command):
            continue
        positional, flags, after = _secretspec_read(command.args_full)
        if SECRETSPEC_HELP & flags:
            continue
        verb = positional[0] if positional else ""
        if verb in VALUE_PRINTERS and _prints(call, command):
            return SECRETSPEC_VALUE_REASON
        if verb == "run" and _dumps_environment({}, after or positional[1:]):
            return SECRETSPEC_RUN_REASON
        if verb == "delete" and "--all" in flags:
            return SECRETSPEC_DELETE_REASON
    return None


SOPS_FLAGS_WITH_VALUE = {
    "--kms", "-k", "--aws-profile", "--gcp-kms", "--hckms", "--azure-kv", "--hc-vault-transit", "--pgp", "-p", "--age",
    "-a", "--extract", "--input-type", "--output-type", "--add-gcp-kms", "--rm-gcp-kms", "--add-hckms", "--rm-hckms",
    "--add-azure-kv", "--rm-azure-kv", "--add-kms", "--rm-kms", "--add-hc-vault-transit", "--rm-hc-vault-transit",
    "--add-age", "--rm-age", "--add-pgp", "--rm-pgp", "--unencrypted-suffix", "--encrypted-suffix",
    "--unencrypted-regex", "--encrypted-regex", "--unencrypted-comment-regex", "--encrypted-comment-regex", "--config",
    "--encryption-context", "--set", "--shamir-secret-sharing-threshold", "--indent", "--output", "--filename-override",
    "--decryption-order", "--keyservice",
}
# The boolean flags the check reads, by the name it keeps for each; `--in-place=false` sets one to false.
SOPS_SWITCHES = {"-d": "decrypt", "--decrypt": "decrypt", "-i": "in-place", "--in-place": "in-place", "-h": "help",
                 "--help": "help", "-v": "help", "--version": "help"}
# sops 3.13 subcommands; `decrypt` is the one the check reads.
SOPS_SUBCOMMANDS = {
    "completion", "exec-env", "exec-file", "publish", "keyservice", "filestatus", "groups", "updatekeys", "decrypt",
    "encrypt", "rotate", "edit", "set", "unset", "help", "h",
}
SOPS_STARTERS = {"admin-key.sh": {"run", "run-shared"}}
# Go's strconv.ParseBool, which sops's flag library uses for `--flag=value`.
TRUE_WORDS = {"1", "t", "T", "TRUE", "true", "True"}
FALSE_WORDS = {"0", "f", "F", "FALSE", "false", "False"}
# The programs that only count or hash their input, each with the plain options it may take (short letters, which may
# be bundled, and long options); `-` names stdin. Any other word, such as `wc --files0-from=-` or `sha256sum -c`,
# which read the input as file names and print them, refuses.
COUNTERS = {
    "wc": ("cmlwL", {"--bytes", "--chars", "--lines", "--words", "--max-line-length"}),
    **{name: ("btz", {"--binary", "--text", "--zero", "--tag"})
       for name in ("sha1sum", "sha224sum", "sha256sum", "sha384sum", "sha512sum", "md5sum", "b2sum")},
    "b3sum": ("", {"--no-names", "--raw"}),
    "cksum": ("z", {"--raw", "--base64", "--untagged", "--tag", "--zero"}),
    "sum": ("rs", {"--sysv"}),
}
FILE_DEVICES = ("/dev/shm/",)
DESCRIPTOR_OPERAND = re.compile(r"\d*-?")
SOPS_REASON = (
    "`sops` decryption prints the decrypted values, and the transcript keeps them. Write the file to a 0600 file: "
    "`(umask 077; sops -d --output <file> <secret>)`, or run the program that needs the values under `sops exec-env "
    "<secret> '<program>'` or `sops exec-file <secret> '<program> {}'`. To check that a file decrypts or compare two "
    "versions, pipe the output into a hash: `sops -d <secret> | sha256sum`."
)


def _sops_words(command):
    """The words after `sops` in command, run directly or by a starter such as `admin-key.sh run`, or None."""
    if command.program == "sops":
        return command.args_full
    args = command.args_full
    if args[:1] and args[0] in SOPS_STARTERS.get(command.program, ()) and args[1:2] \
            and args[1].rsplit("/", 1)[-1] == "sops":
        return args[2:]
    return None


def _read_sops_flags(words, state):
    """Read the flags of words into state (switches by name, `extract`, `output`) up to `--`, or up to the first other
    word when state["stop"] is set; return the other words and the index after the last word read."""
    others, k = [], 0
    while k < len(words) and words[k] != "--":
        word = words[k]
        k += 1
        if not word.startswith("-") or word == "-":
            others.append(word)
            if state["stop"]:
                return others, k
            continue
        name, equals, value = word.partition("=")
        if name in SOPS_SWITCHES:
            state[SOPS_SWITCHES[name]] = value in TRUE_WORDS if equals else True
            continue
        if name in SOPS_FLAGS_WITH_VALUE and not equals:
            value = words[k] if k < len(words) else ""
            k += 1
        if name == "--extract":
            state["extract"] = True
        elif name == "--output":
            state["output"] = value
    return others, k


def _sops_decryption(args):
    """For a `sops` call that decrypts, the flags that sops honours: in the `-d` form those before the file name (sops
    3.13 ignores the rest), in the `decrypt` form those after the subcommand wherever they stand (it ignores those
    before it). None for any other call."""
    state = {"decrypt": False, "in-place": False, "help": False, "extract": False, "output": None, "stop": True}
    others, end = _read_sops_flags(args, state)
    verb = others[0] if others else None
    if state["help"] or (verb in SOPS_SUBCOMMANDS and verb != "decrypt"):
        return None
    if verb == "decrypt":
        state = {"in-place": False, "help": False, "extract": False, "output": None, "stop": False}
        _read_sops_flags(args[end:], state)
        if state["help"]:
            return None
    elif not state["decrypt"]:
        return None
    return state


def _sops_terminal(call, target):
    """Whether a file target of a redirection or `--output` is the terminal: `>(...)`, or a device or process file other
    than `/dev/null` and files under `/dev/shm`. A target that no path can hold, such as one with a NUL byte, is not
    followed."""
    if target.startswith(">("):
        return True
    try:
        for name in call.expand(target):
            path = "/" + os.path.normpath(os.path.join(call.cwd, os.path.expanduser(name))).lstrip("/")
            if path.startswith(DEVICES) and path != NULL_DEVICE and not path.startswith(FILE_DEVICES):
                return True
    except (ValueError, UnicodeError):
        return False
    return False


def _stdout_redirections(command):
    """(operator, target) of each redirection of the command's own standard output, in the order written, with the
    operator's descriptor number left off: the redirections that `stdout_targets` reads."""
    tokens, words, out = command._tokens, command._words, []
    for k, token in enumerate(tokens):
        if words[k] is None and len(stdout_targets(tokens[:k + 1], words[:k + 1])) > len(out):
            target = words[k + 1] if k + 1 < len(words) else None
            out.append((token.lstrip("0123456789"), target or ""))
    return out


def _sink_redirection(call, command):
    """The last redirection of standard output that decides where the command's output goes: its own, or else that of
    the innermost group around it, as `Command.sink` reads them; None when a pipe takes the output first or nothing
    redirects it."""
    own = _stdout_redirections(command)
    if own:
        return own[-1]
    if command.next_stage is not None:
        return None
    for closer in call._group_closers(command.span):
        around = _stdout_redirections(closer)
        if around:
            return around[-1]
        if closer.next_stage is not None:
            return None
    return None


def _redirect_terminal(call, operator, target):
    """Whether the redirection sends standard output to the terminal. `>&` duplicates a descriptor unless its operand is
    a literal word that is no descriptor number, move (`2-`) or close (`-`), and only then names a file; `>`, `>>`,
    `>|` and `&>` always name a file, also one named by digits."""
    if operator == ">&" and (not target or "$" in target or "`" in target or DESCRIPTOR_OPERAND.fullmatch(target)):
        return True
    return _sops_terminal(call, target)


def _counts_or_hashes(stage):
    """Whether the pipe stage only counts or hashes its input: a program of COUNTERS with only its plain options."""
    if stage.program not in COUNTERS:
        return False
    letters, long_options = COUNTERS[stage.program]
    for arg in stage.args_full:
        if arg == "-" or arg in long_options:
            continue
        if not (arg.startswith("-") and not arg.startswith("--") and len(arg) > 1 and set(arg[1:]) <= set(letters)):
            return False
    return True


def _sops_output_kept(call, command, flags):
    """Whether the output of a decrypting sops command stays out of the transcript."""
    if flags["extract"] or flags["in-place"]:
        return True
    if flags["output"]:
        return not _sops_terminal(call, flags["output"])
    if command.runner is not command:
        own = _stdout_redirections(command)
        redirection = own[-1] if own else _sink_redirection(call, command.runner)
        return redirection is not None and not _redirect_terminal(call, *redirection)
    redirection = _sink_redirection(call, command)
    if redirection is not None:
        return not _redirect_terminal(call, *redirection)
    stage = command.sink[1]
    return stage is not None and _counts_or_hashes(stage)


def _sops_reason(call):
    for command in call.commands:
        if call.time_left() <= 0:
            return None
        args = _sops_words(command)
        if args is None:
            continue
        if command.runner is not command and _sops_words(command.runner) is not None:
            continue  # the same command read again for its runner
        decryption = _sops_decryption(args)
        if decryption is not None and not _sops_output_kept(call, command, decryption):
            return SOPS_REASON
    return None


CHECKS = (_infisical_reason, _secretspec_reason, _sops_reason)
