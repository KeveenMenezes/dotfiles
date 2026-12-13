#!/usr/bin/env bash
# Azure Boards over the REST API, with the token of `az login` (the folder's account, via direnv). `az boards` costs
# ~1-2 s of Python start-up per call; the REST answers in ~0.3 s. Sourced by bin/task (the Boards view itself is in our gh-dash fork); needs die
# and warn (task/lib.sh). The token lives only in this process tree's memory (ADO_TOKEN) and reaches curl through
# stdin, never the command line.
#
#   ado_config                      ADO_ORG / ADO_PROJECT: TASK_ADO_ORG / TASK_ADO_PROJECT, or `az devops configure` defaults
#   ado_http METHOD path [json] [content-type]   path relative to the project's _apis/, or a full URL
#   ado_me                          ADO_ME: the signed-in user (System.AssignedTo)
#   ado_wiql "query"                ids, one per line
#   ado_items id,id… [fields]       {value: [...]} (at most 200 ids)
#   ado_create type title [description] [parent]   new work item assigned to me -> id
#   ado_start id                    assigns it to me if nobody has it and moves New/Ready to Active -> state
# With baton (task/baton.sh: baton_on) wiql, items and create go to `baton tracker` (the same REST in Go; the token in a
# header, never on a command line), and the tracker start of a task to `baton tracker start`.

ADO_RESOURCE=499b84ac-1321-427f-aa17-267ca6975798 # Azure DevOps, for az account get-access-token
ADO_API=api-version=7.1

ado_config() {
    [[ -n ${ADO_ORG:-} && -n ${ADO_PROJECT:-} ]] && return 0
    local f="${AZURE_CONFIG_DIR:-$HOME/.azure}/azuredevops/config"
    ADO_ORG=${TASK_ADO_ORG:-$(awk -F' *= *' '$1 == "organization" {print $2; exit}' "$f" 2>/dev/null)}
    ADO_PROJECT=${TASK_ADO_PROJECT:-$(awk -F' *= *' '$1 == "project" {print $2; exit}' "$f" 2>/dev/null)}
    ADO_ORG=${ADO_ORG%/}
    [[ -n $ADO_ORG && -n $ADO_PROJECT ]] ||
        die "Azure DevOps: set TASK_ADO_ORG and TASK_ADO_PROJECT (or: az devops configure -d organization=URL project=NAME)"
    export ADO_ORG ADO_PROJECT
}

ado_token() {
    [[ -n ${ADO_TOKEN:-} ]] && return 0
    ADO_TOKEN=$("${TASK_AZ:-az}" account get-access-token --resource "$ADO_RESOURCE" --query accessToken -o tsv 2>/dev/null) ||
        ADO_TOKEN=""
    [[ -n $ADO_TOKEN ]] || die "Azure: no token from az (az login in this folder's account)"
    export ADO_TOKEN
}

ado_url() { # path -> full URL in the project's _apis, with the api-version; a full URL goes as it is
    local p=$1
    [[ $p == http* ]] && { echo "$p"; return; }
    p="$ADO_ORG/$(jq -rn --arg s "$ADO_PROJECT" '$s | @uri')/_apis/$p"
    [[ $p == *api-version=* ]] || p+="$([[ $p == *\?* ]] && echo '&' || echo '?')$ADO_API"
    echo "$p"
}

ado_http() {
    local m=$1 u body=${3:-} ct=${4:-application/json} out code args
    ado_config
    ado_token
    u=$(ado_url "$2")
    args=(-sS -X "$m" -w '\n%{http_code}' -H "Accept: application/json" -H "Content-Type: $ct")
    [[ -n $body ]] && args+=(--data-binary "$body")
    out=$(printf 'header = "Authorization: Bearer %s"\n' "$ADO_TOKEN" | "${TASK_CURL:-curl}" --config - "${args[@]}" "$u") ||
        { warn "Azure $m ${u%%\?*}: no answer"; return 1; }
    code=${out##*$'\n'}
    out=${out%$'\n'*}
    if [[ ! $code =~ ^[0-9]+$ ]] || ((code >= 400)); then
        warn "Azure $m ${u%%\?*}: HTTP $code $(jq -r '.message? // empty' <<<"$out" 2>/dev/null | head -c 200)"
        return 1
    fi
    printf '%s\n' "$out"
}

ado_me() {
    [[ -n ${ADO_ME:-} ]] && return 0
    ado_config
    ADO_ME=$(ado_http GET "$ADO_ORG/_apis/connectionData" | jq -r '.authenticatedUser.properties.Account["$value"] // empty')
    [[ -n $ADO_ME ]] || die "Azure: could not tell who is signed in"
    export ADO_ME
}

ado_wiql() {
    if baton_on tracker; then baton_run tracker wiql "$1"; return; fi
    ado_http POST "wit/wiql?\$top=200" "$(jq -nc --arg q "$1" '{query: $q}')" | jq -r '.workItems[]?.id'
}

ado_items() { # ids fields
    if baton_on tracker; then baton_run tracker items "$1" "${2:-}"; return; fi
    local f=${2:-System.Id,System.WorkItemType,System.Title,System.State,System.AssignedTo,System.ChangedDate}
    [[ -n $1 ]] || { echo '{"value": []}'; return 0; }
    ado_http GET "wit/workitems?ids=$1&fields=$f"
}

ado_create() { # type title [description] [parent]
    if baton_on tracker; then baton_run tracker create "$@"; return; fi
    local type=$1 title=$2 desc=${3:-} parent=${4:-} ops
    ado_me
    ops=$(jq -nc --arg t "$title" --arg d "$desc" --arg me "$ADO_ME" --arg p "$parent" --arg org "$ADO_ORG" '
        [{op: "add", path: "/fields/System.Title", value: $t},
         {op: "add", path: "/fields/System.AssignedTo", value: $me}]
        + (if $d == "" then [] else [{op: "add", path: "/fields/System.Description", value: ($d | @html)}] end)
        + (if $p == "" then [] else [{op: "add", path: "/relations/-",
              value: {rel: "System.LinkTypes.Hierarchy-Reverse", url: "\($org)/_apis/wit/workItems/\($p)"}}] end)')
    ado_http POST "wit/workitems/\$$(jq -rn --arg s "$type" '$s | @uri')" "$ops" application/json-patch+json | jq -r '.id'
}

ado_start() { # id -> the state after
    local id=$1 cur state who ops
    ado_me
    cur=$(ado_http GET "wit/workitems/$id?fields=System.State,System.AssignedTo") || return 1
    state=$(jq -r '.fields["System.State"] // ""' <<<"$cur")
    who=$(jq -r '.fields["System.AssignedTo"].uniqueName // ""' <<<"$cur")
    ops=$(jq -nc --arg s "$state" --arg who "$who" --arg me "$ADO_ME" '
        (if $who == "" then [{op: "add", path: "/fields/System.AssignedTo", value: $me}] else [] end)
        + (if ($s | test("^(new|ready|proposed|to do)$"; "i")) then [{op: "add", path: "/fields/System.State", value: "Active"}] else [] end)')
    if [[ $ops == "[]" ]]; then echo "$state"; return 0; fi
    ado_http PATCH "wit/workitems/$id" "$ops" application/json-patch+json | jq -r '.fields["System.State"]'
}
