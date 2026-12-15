# Read one scenario. Pass fields as data, never as shell source.
def required($key):
  .[$key] | if type == "string" and test("\\S") then . else error("Missing " + $key) end;

def policy:
  if .mode == "report" then
    "Report only. Read-only. No edits, commits, pushes, pull requests or external messages."
  elif .mode == "review" or .mode == null then
    "Human review. Make local edits if needed. Never commit, push, open a PR or post externally. Stop and wait for the developer."
  else error("Expected mode report or review") end;

required("task") as $task |
required("worker") as $worker |
if ($worker | test("^tpl-worker-[a-z0-9-]+$") | not) then error("Expected an ISX worker template name") else . end |
(if .model == null then {}
else ($models[.model] // error("Unknown model profile")) |
     {model: ((if $provider == "ibm-bob" then "" else "bifrost/" end) + $provider + "/" + required("model"))} +
     (if .effort then {effort: required("effort")} else {} end) end) as $override |
({template: ($worker + $suffix), agent: "opencode"} + $override) as $delegate |
($models.coordinator |
    (if $provider == "ibm-bob" then "" else "bifrost/" end) + $provider + "/" + required("model") +
    (if .effort then "#" + required("effort") else "" end)) as $coordinator_model |
{
  name: (required("name") | select(test("^[a-z0-9]+(-[a-z0-9]+)*$")) // error("Expected a kebab-case scenario name")),
  cron: required("schedule"),
  repo: $workdir,
  workspace: "existing",
  workspace_id: $workspace,
  agent: "opencode",
  model: $coordinator_model,
  disabled: true,
  prompt: ( $coordinator + "\nDelegate parameters\n" + ($delegate | tojson) +
    "\n\nWorker publication policy\n" + policy +
    "\n\nWorker task\n" + $task + "\nInputs\n" + ((.inputs // {}) | tojson) )
}
