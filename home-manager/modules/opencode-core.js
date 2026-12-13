import { spawn } from "node:child_process";

export default {
  id: "core.opencode.root",
  setup(api) {
    if (!process.env.HC_TERMINAL_ID || !process.env.HC_TERMINAL_SOCKET) return;
    let reported;
    let resolving = false;
    let closed = false;
    function selected() {
      const route = api.ui.router.current();
      return route.type === "session" ? route.sessionID : undefined;
    }
    async function update() {
      const current = selected();
      if (closed || resolving || !current || current === reported) return;
      resolving = true;
      try {
        let id = current;
        const seen = new Set();
        while (id && !seen.has(id)) {
          seen.add(id);
          const session = api.data.session.get(id) ??
            await api.client.session.get({ sessionID: id }).catch(() => undefined);
          if (closed || current !== selected() || session?.id !== id) return;
          if (session.parentID) {
            id = session.parentID;
            continue;
          }
          const accepted = await new Promise(resolve => {
            const child = spawn("@claudeTools@/bin/claude-tools", ["core-session", "opencode"], {
              stdio: ["pipe", "ignore", "ignore"],
              timeout: 5000,
              killSignal: "SIGKILL",
            });
            child.once("error", () => resolve(false));
            child.once("close", code => resolve(code === 0));
            child.stdin.on("error", () => resolve(false));
            child.stdin.end(JSON.stringify({ session_id: id }));
          });
          if (accepted && !closed) reported = current;
          return;
        }
      } finally {
        resolving = false;
      }
    }
    const unsubscribe = api.data.listen(update);
    const timer = setInterval(update, 500);
    update();
    return () => {
      closed = true;
      clearInterval(timer);
      unsubscribe();
    };
  },
};
