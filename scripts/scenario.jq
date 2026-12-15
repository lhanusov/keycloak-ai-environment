# Read one scenario. Pass fields as data, never as shell source.
def required($key):
  .[$key] | if type == "string" and test("\\S") then . else error("Missing " + $key) end;

def model($selection; $provider):
  (if $selection | type == "string" then
     $models[$provider][$selection] // error("Unknown Pi model profile: " + $selection)
   elif $selection | type == "object" then $selection
   else error("Expected a Pi model profile or a model and effort") end) |
  (required("model") | select(test("^[A-Za-z0-9][A-Za-z0-9._/-]*$"))
   // error("Invalid Pi model ID")) as $id |
  (.effort // "off") as $effort |
  if ["off", "minimal", "low", "medium", "high", "xhigh"] | index($effort) then
    {model: ($provider + "/" + $id), effort: $effort}
  else error("Invalid Pi thinking level") end;

def default_profile($provider; $role):
  if $models[$provider][$role] then $role else "general" end;

def policy:
  if .mode == "report" then
    "Report only. Read-only. No edits, commits, pushes, pull requests or external messages."
  elif .mode == "review" or .mode == null then
    "Human review. Make local edits if needed. Never commit, push, open a PR or post externally. Stop and wait for the developer."
  else error("Expected mode report or review") end;

required("task") as $task |
required("worker") as $worker |
if ($worker | test("^tpl-worker-[a-z0-9-]+$") | not) then error("Expected an ISX worker template name") else . end |
if ($approved | type != "array" or any(.[]; IN("openai", "anthropic", "ibm-bob") | not))
then error("Invalid private provider approval list") else . end |
([$providers[] as $candidate | select($approved | index($candidate)) | $candidate]) as $eligible |
(.provider // $eligible[0]) as $provider |
if ($eligible | index($provider)) == null then
  error("Select and explicitly approve a provider for private triage")
else . end |
({template: ($worker + $suffix), agent: "pi"} +
 model((.model // default_profile($provider; "report")); $provider)) as $delegate |
model((.coordinator_model // default_profile($provider; "coordinator")); $provider) as $coordinator_model |
{
  name: (required("name") | select(test("^[a-z0-9]+(-[a-z0-9]+)*$")) // error("Expected a kebab-case scenario name")),
  cron: required("schedule"),
  repo: $workdir,
  workspace: "existing",
  workspace_id: $workspace,
  agent: "pi",
  agent_args: ["--model", $coordinator_model.model, "--thinking", $coordinator_model.effort, "--keycloak-automation"],
  disabled: true,
  prompt: ( $coordinator + "\nDelegate parameters\n" + ($delegate | tojson) +
    "\n\nWorker publication policy\n" + policy +
    "\n\nWorker task\n" + $task + "\nInputs\n" + ((.inputs // {}) | tojson) )
}
