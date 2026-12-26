# A jq function over comments, shared by issue-claim and stale-claims: the active
# claims, one {owner, ids, at} per owner in the order they claimed, where ids are
# the owner's claim comments with no matching release or retirement and at is the
# newest one's date. A release cancels its owner's claim comments; a retirement
# only the comment it names, so a claim its owner posts later stays.
def claims: reduce (.[] | . as $c | .body
    | capture("<!-- issue-(?<kind>claim|release|retire) (?<arg>\\{.*?\\}) -->"; "g") | .id = $c.id | .at = $c.created_at) as $m
  ([]; if $m.kind == "claim" then . + [{owner: $m.arg, id: $m.id, at: $m.at}]
    elif $m.kind == "release" then map(select(.owner != $m.arg))
    else (($m.arg | fromjson? | .comment?) // null) as $retired | map(select(.id != $retired)) end)
  | reduce .[] as $c ([]; if any(.[]; .owner == $c.owner)
    then map(if .owner == $c.owner then .ids += [$c.id] | .at = $c.at else . end)
    else . + [{owner: $c.owner, ids: [$c.id], at: $c.at}] end);
