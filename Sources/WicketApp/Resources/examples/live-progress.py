"""Copy this example into extensions/ and open Live Progress.

Only the named action starts the job. Each view reads one snapshot and asks for another while the job runs.
A saved start time stands in for the snapshot that a real background worker would keep up to date."""
import json
import os
import sys
import time

SECONDS = 20
request = json.load(sys.stdin)
action = request.get("action") if request["event"] == "action" else None
if action not in {None, "start"}:
    sys.exit("Unknown Live Progress action.")

state = os.path.join(os.environ["WICKET_DATA_DIR"], "started")
if action == "start":
    with open(state + ".new", "w") as file:
        file.write(str(time.time()))
    os.replace(state + ".new", state)

try:
    with open(state) as file:
        elapsed = max(0, time.time() - float(file.read()))
except (FileNotFoundError, ValueError):
    elapsed = None

view = {"title": "Live Progress"}
if elapsed is not None and elapsed < SECONDS:
    percent = int(100 * elapsed / SECONDS)
    view["body"] = f'<progress label="Sample job" value="{int(elapsed)} of {SECONDS} s" percent="{percent}"/>'
    # Ask for one more read. The finished view leaves this out, which stops the updates.
    view["refreshAfterMs"] = 1000
else:
    view["body"] = "Ready to start." if elapsed is None else "# Finished"
    view["actions"] = [{"type": "run", "action": "start", "title": "Start"}]
print(json.dumps(view))
