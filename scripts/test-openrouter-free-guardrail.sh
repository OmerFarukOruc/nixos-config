#!/usr/bin/env bash
# Run openrouter-free-guardrail against a stand-in for OpenRouter's API and check which models it allows.
set -euo pipefail
script=$(realpath "$(dirname "$0")/../home-manager/modules/openrouter-free-guardrail.sh")
root=$(mktemp -d) || exit 1
trap 'rm -rf -- "$root"' EXIT
mkdir "$root/bin"
export API=$root/api OPENROUTER_MANAGEMENT_KEY=test PATH=$root/bin:$PATH

fail=0
check() { # check <description> <test command...>
  local description=$1
  shift
  if "$@"; then echo "ok: $description"; else
    echo "FAIL: $description"
    fail=1
  fi
}

# The stand-in refuses a write that names a model in $API/refused, with the message OpenRouter sent on 2026-12-15.
cat >"$root/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
method=GET data=
url=${!#}
while (($# > 1)); do
  case $1 in
    --request) method=$2 && shift ;;
    --data) data=$2 && shift ;;
  esac
  shift
done
refuse() {
  jq -cn --arg message "$1" '{error: {message: $message, code: 400}}'
  echo 'curl: (22) The requested URL returned error: 400' >&2
  exit 22
}
path=${url#https://openrouter.ai/api/v1}
case "$method $path" in
  'GET /models') cat "$API/models" ;;
  'GET /workspaces?offset=0') echo '{"data":[{"id":"w1","slug":"default"}]}' ;;
  'GET /keys?workspace_id=w1&offset=0') echo '{"data":[{"name":"threadsift-verify","hash":"k1"}]}' ;;
  'GET /guardrails/policies/model-availability?workspace_id=w1&limit=100&offset=0') jq -c '{data: [.]}' "$API/policy" 2>/dev/null || echo '{"data":[]}' ;;
  GET\ *'offset='*) echo '{"data":[]}' ;;
  'GET /guardrails/policies/model-availability/p1?workspace_id=w1') jq -c '{data: .}' "$API/policy" ;;
  'PUT /guardrails/policies/model-availability/p1' | 'POST /guardrails/policies/model-availability')
    [[ ! -s $API/refusal ]] || refuse "$(<"$API/refusal")"
    refused=$(jq -r --rawfile refused "$API/refused" '[.config.allowed_models[] | select(IN($refused | split("\n")[]))] | if $one then .[:1] else . end | join(", ")' --argjson one "$(test -e "$API/one-by-one" && echo true || echo false)" <<<"$data")
    [[ -z $refused ]] || refuse "Invalid allowed_models: $refused"
    jq -c '. + {id: "p1", opted_out_api_key_hashes: (.opted_out_api_key_hashes // [])}' <<<"$data" >"$API/policy"
    echo '{"data":{}}'
    ;;
  *) echo "unexpected call: $method $path" >&2 && exit 2 ;;
esac
STUB
chmod +x "$root/bin/curl"

# scenario <name>: the model list of 2026-12-17 in short, and a policy that still allows a withdrawn model.
scenario() {
  echo "# $1"
  rm -rf -- "$API"
  mkdir "$API"
  jq -n '
    def model($id; $slug; $price): {id: $id, canonical_slug: $slug, alias_target: null, pricing: {prompt: $price, completion: $price}, supported_parameters: ["structured_outputs"]};
    {data: [
      model("z-ai/glm-5.3:free"; "z-ai/glm-5.3-20260816"; "0"),
      (model("~z-ai/glm-latest:free"; "~z-ai/glm-latest"; "0") | .alias_target = {slug: "z-ai/glm-5.3"}),
      model("z-ai/glm-5.3"; "z-ai/glm-5.3-20260816"; "0.0000014"),
      model("liquid/lfm-3-1.7b:free"; "liquid/lfm-3-1.7b-20261106"; "0"),
      model("meta/muse-ember-1.1"; "meta/muse-ember-1.1-20261208"; "0.00000007"),
      model("example/preview"; "example/preview-20261201"; "0"),
      model("openrouter/free"; "openrouter/free"; "0")
    ]}' >"$API/models"
  jq -n '{id: "p1", name: "threadsift-free-only", api_key_hashes: ["k1"], member_ids: [], opted_out_api_key_hashes: [],
    config: {allow_safety_retention_openai: false, allowed_models: ["liquid/lfm-3-1.7b-20261106:free", "meta/muse-ember-1.1-20261208:free", "openrouter/free"]}}' >"$API/policy"
  echo '~z-ai/glm-latest:free' >"$API/refused"
  : >"$API/refusal"
}

run() {
  cp "$API/policy" "$API/before" 2>/dev/null || true
  code=0
  bash -euo pipefail "$script" >"$API/out" 2>&1 || code=$?
}
allowed() { jq -r '.config.allowed_models | sort | join(" ")' "$API/policy"; }

scenario "an alias OpenRouter lists as free but refuses in a policy"
run
check "the run succeeds" test "$code" = 0
check "the policy allows each free model by its own name, without the alias, the withdrawn model or a free price on a name that is not a free variant" \
  test "$(allowed)" = "liquid/lfm-3-1.7b-20261106:free openrouter/free z-ai/glm-5.3-20260816:free"
check "a setting of the policy survives" test "$(jq .config.allow_safety_retention_openai "$API/policy")" = false

scenario "a listed free model OpenRouter has withdrawn"
printf '%s\n' 'z-ai/glm-5.3-20260816:free' >>"$API/refused"
run
check "the run succeeds and allows the other free models" test "$code $(allowed)" = "0 liquid/lfm-3-1.7b-20261106:free openrouter/free"
check "the log names the refused model" grep -q 'refuses z-ai/glm-5.3-20260816:free' "$API/out"

scenario "a router whose fixed name is not openrouter/free"
jq '(.data[] | select(.id == "openrouter/free")).canonical_slug = "example/router"' "$API/models" >"$API/renamed"
mv "$API/renamed" "$API/models"
run
check "the policy leaves the router out" test "$code $(allowed)" = "0 liquid/lfm-3-1.7b-20261106:free z-ai/glm-5.3-20260816:free"

scenario "no policy yet and two withdrawn models, refused one at a time"
rm "$API/policy"
touch "$API/one-by-one"
printf '%s\n' 'z-ai/glm-5.3-20260816:free' 'liquid/lfm-3-1.7b-20261106:free' >>"$API/refused"
run
check "the run creates the policy with the remaining model" test "$code $(allowed)" = "0 openrouter/free"

scenario "every free model refused"
printf '%s\n' 'z-ai/glm-5.3-20260816:free' 'liquid/lfm-3-1.7b-20261106:free' 'openrouter/free' >>"$API/refused"
run
check "the run fails and keeps the policy, because an empty list allows every model" test "$code $(cmp "$API/before" "$API/policy" && echo kept)" = "1 kept"

scenario "a write refused for another reason"
echo 'Invalid allowed_providers: example' >"$API/refusal"
run
check "the run fails and keeps the policy" test "$code $(cmp "$API/before" "$API/policy" && echo kept)" = "1 kept"
check "the log holds the reason" grep -q 'Invalid allowed_providers: example' "$API/out"

exit "$fail"
