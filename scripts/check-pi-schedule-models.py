"""Check scheduled model settings against the coordinator's native Pi catalog."""

import json
import subprocess
import sys
import threading
from pathlib import Path


def check_models(machine, jobs):
    selections = {}
    for job in jobs["automations"]:
        args = job["agent_args"]
        selections.setdefault(args[1], set()).add(args[3])

    # Pi loads the installed Bob provider without loading coordinator hooks,
    # acquiring its lease, or starting an MCP connection.
    start_pi = """
args=(--mode rpc --no-session --no-mcp --no-extensions --offline --no-approve)
bob="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/extensions/00-keycloak-bob.ts"
if [[ -r $bob ]]; then args+=(-e "$bob"); fi
exec pi "${args[@]}"
"""
    command = ["isx", "exec", "--stdin", machine, "--", "bash", "-ec", start_pi]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as pi:
        def stop():
            pi.terminate()
            try:
                pi.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pi.kill()

        timeout = threading.Timer(30, stop)
        timeout.start()
        request_id = 0

        def request(kind, **fields):
            nonlocal request_id
            request_id += 1
            payload = {"type": kind, "id": str(request_id), **fields}
            pi.stdin.write(json.dumps(payload) + "\n")
            pi.stdin.flush()
            for line in pi.stdout:
                response = json.loads(line)
                if response.get("type") == "response" and response.get("id") == str(request_id):
                    return response.get("data") if response.get("success") is True else None
            raise ValueError("No response from Pi")

        try:
            for model, efforts in selections.items():
                provider, model_id = model.split("/", 1)
                selected = request("set_model", provider=provider, modelId=model_id)
                if not isinstance(selected, dict) or (
                    selected.get("provider"), selected.get("id")
                ) != (provider, model_id):
                    raise ValueError(f"Coordinator Pi does not advertise model {model}.")
                result = request("get_available_thinking_levels")
                levels = result.get("levels") if isinstance(result, dict) else None
                if not isinstance(levels, list) or not levels:
                    raise ValueError(f"Cannot read coordinator Pi thinking levels for {model}.")
                unsupported = sorted(efforts.difference(levels))
                if unsupported:
                    levels_text = ", ".join(levels)
                    missing = ", ".join(unsupported)
                    raise ValueError(
                        f"Coordinator Pi does not advertise {model} with {missing} thinking. "
                        f"Available: {levels_text}."
                    )
        finally:
            pi.stdin.close()
            pi.wait()
            timeout.cancel()
        if pi.returncode:
            raise ValueError("Coordinator Pi capability check did not finish cleanly.")


if __name__ == "__main__":
    try:
        check_models(sys.argv[1], json.loads(Path(sys.argv[2]).read_text(encoding="utf-8")))
    except ValueError as error:
        print(f"triage setup: {error}", file=sys.stderr)
        sys.exit(1)
    except (OSError, KeyError, TypeError, IndexError):
        print("triage setup: Cannot check coordinator Pi thinking levels.", file=sys.stderr)
        sys.exit(1)
