# Read one scenario. Pass fields as data, never as shell source.
def required($key):
  .[$key] | if type == "string" and test("\\S") then . else error("Missing " + $key) end;

def policy:
  if .mode == "report" then
    "Report only. Read-only. No edits, commits, pushes, pull requests or external messages."
  elif .mode == "review" or .mode == null then
    "Human review. Make local edits if needed. Never commit, push, open a PR or post externally. Stop and wait for the developer."
  elif .mode == "draft-pr" then
    (required("repository") | select(test("^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$")) // error("Expected repository owner/repo")) as $repo |
    "Draft PR authorized only for \($repo). Verify the remote and base, run relevant tests, commit the requested changes on a new branch and push it to an authorized remote. Open a draft PR only. Never force push, merge or publish unrelated work. Stop on ambiguity or failed checks."
  else error("Expected mode report, review or draft-pr") end;

.task //= $legacy_task |
required("task") as $task |
required("worker") as $worker |
if ($workers | index($worker)) == null then error("Unavailable worker " + $worker) else . end |
(if .model == null then {}
else ($models[.model] // error("Unknown model profile")) |
     {model: ($provider + "/" + required("model"))} +
     (if .effort then {effort: required("effort")} else {} end) end) as $override |
({template: $worker, agent: "opencode"} + $override) as $delegate |
{
  name: required("name"),
  schedule: (.schedule // "0 9 * * 1-5"),
  mode: (.mode // "review"),
  prompt: ( $coordinator + "\nDelegate parameters\n" + ($delegate | tojson) +
    "\n\nWorker publication policy\n" + policy +
    "\n\nWorker task\n" + $task + "\nInputs\n" + ((.inputs // {}) | tojson) )
}
