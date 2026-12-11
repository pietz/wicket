import argparse, json, os, sys, uuid

# An ACP v1 agent over stdio for tests. Sessions and every line received are kept in --state, so a
# fresh process can resume or load the last one and a test can read what Wicket sent; the agent is
# signed out while --state holds a file named signed-out. Each answer is "Answer to: <question>".
parser = argparse.ArgumentParser()
parser.add_argument("--state", required=True)
parser.add_argument("--caps", default="")  # resume, load, antigravity-append, close, delete, auth-status
parser.add_argument("--options", default="none")  # config, modes, none
parser.add_argument("--protocol", type=int, default=1)
parser.add_argument("--permission", default="none")  # none, ask, always-only
parser.add_argument("--busy", action="store_true")
parser.add_argument("--missing", action="store_true")  # resume and load find no session
args, _ = parser.parse_known_args()
caps = set(filter(None, args.caps.split(",")))
sessions_file = os.path.join(args.state, "sessions.json")
sessions = json.load(open(sessions_file)) if os.path.exists(sessions_file) else {}
log = open(os.path.join(args.state, "log.jsonl"), "a")
with open(os.path.join(args.state, "opencode-config.jsonl"), "a") as environment:
    environment.write(json.dumps(os.environ.get("OPENCODE_CONFIG_CONTENT")) + "\n")
config = {"model": "small", "thought_level": "low", "mode": "ask"}
pending = None  # the prompt waiting on a permission: (id, session, text)


def send(message):
    print(json.dumps({"jsonrpc": "2.0", **message}), flush=True)


def update(session, body):
    send({"method": "session/update", "params": {"sessionId": session, "update": body}})


def text(kind, value, message=None):
    body = {"sessionUpdate": kind, "content": {"type": "text", "text": value}}
    if message:
        body["messageId"] = message
    return body


def choices(values):
    return [{"value": v, "name": v.capitalize(), "description": "The " + v + " one."} for v in values]


def options():
    if args.options == "modes":
        modes = [{"id": m, "name": m.capitalize()} for m in ["ask", "code"]]
        return {"modes": {"currentModeId": config["mode"], "availableModes": modes}}
    if args.options != "config":
        return {}
    levels = ["low", "high"] if config["model"] == "large" else ["low"]
    return {"configOptions": [
        {"id": "model", "name": "Model", "category": "model", "type": "select",
         "currentValue": config["model"], "options": choices(["small", "large"])},
        {"id": "thought_level", "name": "Thinking", "category": "thought_level", "type": "select",
         "currentValue": config["thought_level"], "options": choices(levels)},
        {"id": "mode", "name": "Mode", "category": "mode", "type": "select", "currentValue": config["mode"],
         "options": [{"group": "safe", "name": "Safe", "options": choices(["ask"])},
                     {"group": "auto", "name": "Auto", "options": choices(["auto"])}]},
        {"id": "verbose", "name": "Verbose", "type": "boolean", "currentValue": False},
    ]}


def save():
    json.dump(sessions, open(sessions_file, "w"))


def answer(id, session, question, outcome="Answer to: "):
    update(session, text("agent_message_chunk", outcome, "a1"))
    update(session, text("agent_message_chunk", question, "a1"))
    sessions[session].append([question, outcome + question])
    save()
    send({"id": id, "result": {"stopReason": "end_turn"}})


def handle(message):
    global pending
    id, method, params = message.get("id"), message.get("method"), message.get("params", {})
    signed_out = os.path.exists(os.path.join(args.state, "signed-out"))
    if method is None:
        if pending and id == "perm":
            outcome = message["result"]["outcome"]
            prompt, session, question = pending
            pending = None
            if outcome["outcome"] == "cancelled":
                send({"id": prompt, "result": {"stopReason": "cancelled"}})
            elif outcome["optionId"] == "once":
                update(session, {"sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed"})
                answer(prompt, session, question)
            else:
                answer(prompt, session, question, "Denied: ")
    elif method == "initialize":
        session_caps = {c: {} for c in ["resume", "close", "delete"] if c in caps}
        agent = {"loadSession": "load" in caps, "sessionCapabilities": session_caps}
        if "antigravity-append" in caps:
            agent["_meta"] = {"antigravity": {"systemPrompt": {"append": True}}}
        if "auth-status" in caps:
            agent["auth"] = {"status": {}}
        send({"id": id, "result": {"protocolVersion": args.protocol, "agentCapabilities": agent}})
    elif method == "auth/status":
        send({"id": id, "result": {"state": "unauthenticated" if signed_out else "authenticated"}})
    elif method == "session/new":
        if signed_out:
            return send({"id": id, "error": {"code": -32000, "message": "Authentication required"}})
        session = "s-" + uuid.uuid4().hex[:8]
        sessions[session] = []
        save()
        send({"id": id, "result": {"sessionId": session, **options()}})
    elif method in ("session/resume", "session/load"):
        session = params["sessionId"]
        if args.busy:
            return send({"id": id, "error": {"code": -32602, "message": "Session busy"}})
        if args.missing or session not in sessions:
            return send({"id": id, "error": {"code": -32002, "message": "Resource not found: " + session}})
        if method == "session/load":
            for question, reply in sessions[session]:
                update(session, text("user_message_chunk", question))
                update(session, text("agent_message_chunk", reply, "old"))
        send({"id": id, "result": options()})
    elif method == "session/set_config_option":
        option = next((o for o in options()["configOptions"] if o["id"] == params["configId"]), None)
        values = [c["value"] for g in option["options"] for c in g.get("options", [g])] if option else []
        if params["value"] not in values:
            return send({"id": id, "error": {"code": -32602, "message": "Invalid value"}})
        config[params["configId"]] = params["value"]
        if config["model"] == "small":
            config["thought_level"] = "low"
        send({"id": id, "result": options()})
    elif method == "session/set_mode":
        config["mode"] = params["modeId"]
        send({"id": id, "result": {}})
    elif method == "session/prompt":
        session = params["sessionId"]
        question = params["prompt"][-1]["text"]
        update(session, text("agent_thought_chunk", "Thinking"))
        update(session, {"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Run ls", "kind": "execute",
                         "rawInput": {"command": "ls -la"}, "locations": [{"path": "/tmp/a"}]})
        if args.permission == "none":
            return answer(id, session, question)
        pending = (id, session, question)
        kinds = ["allow_always", "reject_always"] if args.permission == "always-only" else \
            ["allow_once", "allow_always", "reject_once"]
        ids = {"allow_once": "once", "allow_always": "always", "reject_once": "no", "reject_always": "never"}
        send({"id": "perm", "method": "session/request_permission", "params": {
            "sessionId": session, "toolCall": {"toolCallId": "t1"},
            "options": [{"optionId": ids[k], "name": k, "kind": k} for k in kinds]}})
    elif method == "session/cancel":
        pass  # the prompt ends as cancelled once its open permission is answered as cancelled
    elif method in ("session/close", "session/delete"):
        sessions.pop(params["sessionId"], None)
        save()
        send({"id": id, "result": {}})
    elif id is not None:
        send({"id": id, "error": {"code": -32601, "message": "Method not found"}})


for line in sys.stdin:
    log.write(line)
    log.flush()
    handle(json.loads(line))
