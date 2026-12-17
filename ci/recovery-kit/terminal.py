"""Runs a command on a pseudo terminal and types the answers, as a person would.

As a program it takes lines of PROMPT<tab>ANSWER on standard input and the command as its arguments.
"""

import os
import pty
import select
import subprocess
import sys
import termios
import time


class Terminal:
    def __init__(self, command: list[str], env: dict[str, str] | None = None) -> None:
        self.shown = b""
        self.read_to = 0
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            try:
                os.execvpe(command[0], command, dict(os.environ) if env is None else env)
            finally:
                os._exit(127)

    def _more(self, deadline: float) -> bool:
        ready, _, _ = select.select([self.fd], [], [], max(0, deadline - time.monotonic()))
        if not ready:
            raise TimeoutError(f"the terminal still shows:\n{self.text()}")
        try:
            data = os.read(self.fd, 65536)
        except OSError:
            data = b""
        self.shown += data
        return bool(data)

    def expect(self, text: str, seconds: float = 120) -> None:
        deadline = time.monotonic() + seconds
        while (at := self.shown.find(text.encode(), self.read_to)) < 0:
            if not self._more(deadline):
                raise AssertionError(f"the command ended before it showed {text!r}:\n{self.text()}")
        self.read_to = at + len(text)

    def type(self, text: str) -> None:
        os.write(self.fd, text.encode())

    def answer(self, prompt: str, text: str) -> None:
        self.expect(prompt)
        self.type(text + "\n")

    def wait_until_hidden(self, seconds: float = 120) -> None:
        """Until a program reads whole lines without showing them. A shell prompt hides too, but reads single keys."""
        deadline = time.monotonic() + seconds
        while (modes := termios.tcgetattr(self.fd)[3]) & termios.ECHO or not modes & termios.ICANON:
            if time.monotonic() > deadline:
                raise TimeoutError(f"the terminal never hid what is typed:\n{self.text()}")
            time.sleep(0.01)

    def finish(self, seconds: float = 300) -> int:
        deadline = time.monotonic() + seconds
        while self._more(deadline):
            pass
        status = os.waitstatus_to_exitcode(os.waitpid(self.pid, 0)[1])
        os.close(self.fd)
        return status

    def text(self) -> str:
        return self.shown.decode(errors="replace").replace("\r\n", "\n")


def without_terminal(command: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command, stdin=subprocess.DEVNULL, start_new_session=True, capture_output=True, text=True, check=False
    )


if __name__ == "__main__":
    answers = [line.split("\t") for line in sys.stdin.read().splitlines()]
    terminal = Terminal(sys.argv[1:])
    for prompt, text in answers:
        terminal.answer(prompt, text)
    status = terminal.finish()
    print(terminal.text())
    sys.exit(status)
