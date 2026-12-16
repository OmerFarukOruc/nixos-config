//! Two independent local grants on one existing line. No terminal I/O.
use super::{
    Arc, Conn, Core, Duration, Line, LineState, RpcError, State, To, Value, conn_key, json, named,
};
use serde::{Deserialize, Serialize};
use std::sync::{Weak, atomic::Ordering};
use std::time::Instant;

#[derive(clap::Subcommand, Serialize, Deserialize)]
pub enum Action {
    /// Allow one machine/tID for up to an hour. Both sides run this.
    Open {
        target: String,
        #[arg(long, default_value_t = 3600)]
        ttl: u64,
    },
    /// Show the local channel and its retained reports.
    Inbox,
    /// Wait up to five minutes for a report past the number already seen.
    Wait { channel: String, after: usize },
    /// Send once. Reuse the same channel, id and text after a timeout.
    Send {
        channel: String,
        id: String,
        text: String,
    },
    /// Forget the grant and reports locally and notify the peer.
    Revoke { channel: String },
}

#[derive(Serialize, Deserialize)]
enum Body {
    Open,
    Report {
        receiver: String,
        id: String,
        text: String,
    },
    Revoke,
}
#[derive(Serialize, Deserialize)]
struct Packet {
    from: u32,
    to: u32,
    sender: String,
    body: Body,
}

#[derive(Eq, PartialEq, Clone)]
struct Agent {
    pid: i32,
    start: u64,
    program: Option<u64>,
    executable: Option<(u64, u64)>,
}

pub(crate) struct Grant {
    agent: Agent,
    line: Weak<Line>,
    target: String,
    other: u32,
    expires: Instant,
    channel: String,
    remote: Option<String>,
    reports: Vec<(String, String)>,
    changed: tokio::sync::watch::Sender<()>,
}

fn denied() -> RpcError {
    RpcError::new(
        "denied",
        "no matching live agent pair",
        "both agents must open each other's machine/tID on the same connection",
    )
}

fn process(pid: i32) -> Option<(i32, i32, u64)> {
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    // Fields 4, 8 and 22 after the parenthesized comm (field 2).
    let tail = stat
        .rsplit_once(')')?
        .1
        .split_whitespace()
        .collect::<Vec<_>>();
    let parent = tail.get(4 - 3)?.parse().ok()?;
    let foreground = tail.get(8 - 3)?.parse().ok()?;
    Some((parent, foreground, tail.get(22 - 3)?.parse().ok()?))
}

fn agent(st: &State, id: u32) -> Option<Agent> {
    let t = st.reg.terminals.get(&id)?;
    let pid = t.pid? as i32;
    if !t.is_live() || !t.reported {
        return None;
    }
    let (_, fg, start) = process(pid)?;
    use std::os::unix::fs::MetadataExt;
    // Non-dumpable agents hide exe and cwd. Read the foreground group
    // directly from stat even when Core has no cached cwd-based record.
    let exe = std::fs::metadata(format!("/proc/{pid}/exe")).ok();
    (fg == pid).then_some(Agent {
        executable: exe.map(|e| (e.dev(), e.ino())),
        pid,
        start,
        program: t.program_started_ms,
    })
}

// The socket peer must descend from the agent. HC_TERMINAL_ID alone is a hint.
fn owns(mut pid: i32, agent: &Agent) -> bool {
    for _ in 0..64 {
        let Some((parent, _, start)) = process(pid) else {
            return false;
        };
        if pid == agent.pid {
            return start == agent.start;
        }
        if parent <= 1 {
            return false;
        }
        pid = parent;
    }
    false
}

// A remote close stops delivery. Accepted reports remain until local
// revoke, expiry, agent exit or replacement.
fn readable(st: &State, id: u32) -> bool {
    st.pairs
        .get(&id)
        .is_some_and(|g| g.expires > Instant::now() && agent(st, id).as_ref() == Some(&g.agent))
}

fn connected(g: &Grant) -> bool {
    g.line
        .upgrade()
        .is_some_and(|line| !line.closed.load(Ordering::Acquire))
}

fn current(st: &State, id: u32) -> bool {
    readable(st, id) && st.pairs.get(&id).is_some_and(connected)
}

fn token(s: &str) -> bool {
    s.len() == 32 && s.bytes().all(|b| b.is_ascii_hexdigit())
}

fn close(g: &mut Grant) {
    g.line = Weak::new();
    g.changed.send_replace(());
}

fn bind(g: &mut Grant, remote: &str) -> Result<(), RpcError> {
    if !token(remote) {
        return Err(denied());
    }
    // A replacement may reuse an address. Never carry the previous
    // consent to a new channel, even on a retry of the original open.
    if g.remote.as_deref().is_some_and(|r| r != remote) {
        close(g);
        return Err(denied());
    }
    g.remote = Some(remote.into());
    Ok(())
}

pub(super) fn incoming(core: &Core, line: &Arc<Line>, params: Value) -> Result<Value, RpcError> {
    let p: Packet = serde_json::from_value(params).map_err(|_| denied())?;
    let mut st = core.lock();
    if !current(&st, p.to) {
        return Err(denied());
    }
    let g = st.pairs.get_mut(&p.to).ok_or_else(denied)?;
    if g.other != p.from || !g.line.ptr_eq(&Arc::downgrade(line)) {
        return Err(denied());
    }
    if matches!(p.body, Body::Open) {
        bind(g, &p.sender)?;
        return Ok(json!({"channel":g.channel}));
    }
    if g.remote.as_ref() != Some(&p.sender) {
        return Err(denied());
    }
    match p.body {
        Body::Report { receiver, id, text } if receiver == g.channel => {
            if id.is_empty()
                || id.len() > 64
                || !id
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
                || text.is_empty()
                || text.len() > 4096
                || text
                    .chars()
                    .any(|c| c.is_control() && !matches!(c, '\n' | '\t'))
            {
                return Err(RpcError::new(
                    "invalid",
                    "invalid report",
                    "use a short ASCII id and 1-4096 bytes of plain text",
                ));
            }
            if let Some((_, old)) = g.reports.iter().find(|(k, _)| *k == id) {
                if *old != text {
                    return Err(RpcError::new(
                        "conflict",
                        "report id already used",
                        "choose a new id",
                    ));
                }
            } else {
                if g.reports.len() >= 32 {
                    return Err(RpcError::new(
                        "full",
                        "inbox full",
                        "revoke and open a fresh pair",
                    ));
                }
                g.reports.push((id, text));
                g.changed.send_replace(());
            }
        }
        Body::Revoke => close(g),
        _ => return Err(denied()),
    }
    Ok(json!(true))
}

pub(crate) fn peer(
    core: &Core,
    conn: Option<&Arc<Conn>>,
    params: Value,
) -> Result<Value, RpcError> {
    let key = conn_key(conn.ok_or_else(denied)?);
    let line = core
        .lock()
        .peer_lines
        .values()
        .find(|(k, _)| *k == key)
        .map(|(_, l)| l.clone())
        .ok_or_else(denied)?;
    incoming(core, &line, params)
}

fn inbox(g: &Grant) -> Value {
    let reports: Vec<_> = g
        .reports
        .iter()
        .map(|(id, text)| json!({"from":g.target,"id":id,"text":text}))
        .collect();
    json!({"channel":g.channel,"target":g.target,"paired":g.remote.is_some() && connected(g),"closed":!connected(g),"reports":reports})
}

pub(crate) async fn local(core: &Core, pid: Option<i32>, params: Value) -> Result<Value, RpcError> {
    let id = params["terminal"]
        .as_str()
        .and_then(crate::terminals::parse_id)
        .ok_or_else(denied)?;
    let action: Action = serde_json::from_value(params["action"].clone()).map_err(|_| denied())?;
    if let Action::Wait { channel, after } = &action {
        let (mut changed, mut disconnected, timeout) = {
            let st = core.lock();
            let g = st
                .pairs
                .get(&id)
                .filter(|g| g.channel == *channel)
                .ok_or_else(denied)?;
            if !readable(&st, id)
                || !owns(pid.ok_or_else(denied)?, &g.agent)
                || *after > g.reports.len()
            {
                return Err(denied());
            }
            let Some(line) = g.line.upgrade() else {
                return Ok(inbox(g));
            };
            let disconnected = line.disconnected.subscribe();
            if g.reports.len() > *after || !connected(g) {
                return Ok(inbox(g));
            }
            (
                g.changed.subscribe(),
                disconnected,
                g.expires
                    .saturating_duration_since(Instant::now())
                    .min(Duration::from_secs(300)),
            )
        };
        tokio::select! {
            _=changed.changed()=>(),
            _=disconnected.changed()=>(),
            _=tokio::time::sleep(timeout)=>(),
        }
        let st = core.lock();
        if !readable(&st, id) {
            return Err(denied());
        }
        return st
            .pairs
            .get(&id)
            .filter(|g| g.channel == *channel)
            .map(inbox)
            .ok_or_else(denied);
    }
    let (line, packet) = {
        let mut st = core.lock();
        let me = agent(&st, id).ok_or_else(denied)?;
        if !owns(pid.ok_or_else(denied)?, &me) {
            return Err(denied());
        }
        st.pairs.retain(|_, g| g.expires > Instant::now());
        if !readable(&st, id) {
            st.pairs.remove(&id);
        }
        if let Some(g) = st.pairs.get(&id).filter(|g| !connected(g)) {
            match &action {
                Action::Inbox => return Ok(inbox(g)),
                Action::Revoke { channel } if channel == &g.channel => {
                    st.pairs.remove(&id);
                    return Ok(json!({"revoked":true,"peer_confirmed":false}));
                }
                Action::Open { .. } => {
                    return Err(RpcError::new(
                        "closed",
                        "previous inbox retained",
                        "read it and revoke locally before pairing again",
                    ));
                }
                _ => return Err(denied()),
            }
        }
        if let Action::Open { target, ttl } = &action {
            let invalid = || {
                RpcError::new(
                    "invalid",
                    "invalid pair target or lifetime",
                    "use machine/tID and --ttl 1..3600",
                )
            };
            let (prefix, addr) = target.split_once('/').ok_or_else(invalid)?;
            let other = crate::terminals::parse_id(addr).ok_or_else(invalid)?;
            if !(1..=3600).contains(ttl) {
                return Err(invalid());
            }
            let remote = match named(core, &st, prefix)? {
                Some(To::Machine(m)) => m.id,
                Some(To::Peer { id, .. }) => id,
                None => return Err(denied()),
            };
            // If each Core dialed the other, both choose the line dialed
            // by the lower Core ID. A grant never migrates between lines.
            let outgoing = match st.lines.get(&remote) {
                Some(LineState::Connected(l)) if !l.closed.load(Ordering::Acquire) => Some(l),
                _ => None,
            };
            let incoming = st
                .peer_lines
                .get(&remote)
                .map(|(_, l)| l)
                .filter(|l| !l.closed.load(Ordering::Acquire));
            let line = if let Some(g) = st.pairs.get(&id) {
                // A later reciprocal connection cannot redirect an open retry.
                outgoing
                    .into_iter()
                    .chain(incoming)
                    .find(|line| g.line.ptr_eq(&Arc::downgrade(line)))
            } else if core.info.id < remote {
                outgoing.or(incoming)
            } else {
                incoming.or(outgoing)
            }
            .ok_or_else(denied)?
            .clone();
            let g = st.pairs.entry(id).or_insert_with(|| Grant {
                agent: me,
                line: Arc::downgrade(&line),
                target: target.clone(),
                other,
                expires: Instant::now() + Duration::from_secs(*ttl),
                channel: crate::platform::random_hex(),
                remote: None,
                reports: Vec::new(),
                changed: tokio::sync::watch::channel(()).0,
            });
            if g.target != *target {
                return Err(denied());
            }
        }
        let g = st.pairs.get(&id).ok_or_else(denied)?;
        let body = match action {
            Action::Inbox => return Ok(inbox(g)),
            Action::Open { .. } if g.remote.is_some() => return Ok(inbox(g)),
            Action::Open { .. } => Body::Open,
            Action::Send { channel, id, text } if channel == g.channel => Body::Report {
                receiver: g.remote.clone().ok_or_else(denied)?,
                id,
                text,
            },
            Action::Revoke { channel } if channel == g.channel => Body::Revoke,
            _ => return Err(denied()),
        };
        let line = g.line.upgrade().ok_or_else(denied)?;
        let packet = Packet {
            from: id,
            to: g.other,
            sender: g.channel.clone(),
            body,
        };
        if matches!(packet.body, Body::Revoke) {
            st.pairs.remove(&id);
        }
        (line, packet)
    };
    let reply = line
        .call(
            "paired agent",
            "pair.packet",
            json!(packet),
            Duration::from_secs(8),
        )
        .await;
    match packet.body {
        Body::Revoke => {
            Ok(json!({"revoked":true,"peer_confirmed":matches!(reply,Ok(Value::Bool(true)))}))
        }
        Body::Report { .. } => {
            if reply? == true {
                Ok(json!({"delivered":true}))
            } else {
                Err(denied())
            }
        }
        Body::Open => {
            let mut st = core.lock();
            if !readable(&st, id) {
                return Err(denied());
            }
            let g = st
                .pairs
                .get_mut(&id)
                .filter(|g| g.channel == packet.sender)
                .ok_or_else(denied)?;
            if !connected(g) {
                return Ok(inbox(g));
            }
            match reply {
                Ok(r) => bind(g, r["channel"].as_str().ok_or_else(denied)?)?,
                Err(e) if e.kind == "denied" => (),
                Err(e) => return Err(e),
            }
            Ok(inbox(g))
        }
    }
}
