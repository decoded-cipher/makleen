# makleen: what AI coding agents leave behind. Sourced by the makleen entry script.

AGENT_WORKTREES=('*/.claude/worktrees/*' '~/.codex/worktrees/*' '~/.cursor/worktrees/*' '~/conductor/workspaces/*')
TEMP_DIRS=('/private/tmp/*' '/tmp/*' '/private/var/folders/*' '/var/folders/*')
typeset -a AGENT_WT CLAUDE_TMP_GONE
# Ignored files a worktree can lose; any other ignored file makes it "check first".
REGEN_NAMES=(node_modules .next .nuxt .svelte-kit .turbo .parcel-cache .angular .expo .vite .cache .eslintcache
  dist out build coverage target Pods .gradle .cxx .dart_tool __pycache__ .pytest_cache .mypy_cache .ruff_cache
  .DS_Store '*.log' '*.pyc' '*.tsbuildinfo')

agent_idle() {  # path... -> REPLY days idle
  local f x t=0
  for f in "$@"; do [[ -e $f ]] && { x=$(zstat +mtime $f); (( x > t )) && t=$x }; done
  REPLY=$(( (EPOCHSECONDS - t) / 86400 ))
  (( REPLY >= AGENT_IDLE_DAYS ))
}

agent_tool() {  # worktree -> REPLY, empty outside the agents' folders
  case $1 in
    */.claude/worktrees/*|$CLAUDE_TMP/*) REPLY="Claude Code" ;;
    $HOME/.codex/*)                      REPLY=Codex ;;
    $HOME/.cursor/*)                     REPLY=Cursor ;;
    $HOME/conductor/*)                   REPLY=Conductor ;;
    *)                                   REPLY= ;;
  esac
}

# A repo or worktree inside the folder has uncommitted changes, or commits nothing else has.
git_work_inside() {  # dir
  local g r
  for g in $1/{*/,*/*/,*/*/*/}.git; do
    r=${g:h}
    if [[ -d $g ]]; then
      [[ -n $(git -C $r --no-optional-locks status --porcelain 2>/dev/null | head -n1) ]] && return 0
      [[ -n $(git -C $r rev-list -n1 --branches --not --remotes 2>/dev/null) ]] && return 0
    else
      worktree_safe $r || return 0
    fi
  done
  return 1
}

agent_claude_temp() {
  [[ -d $CLAUDE_TMP && -d $HOME/.claude/sessions ]] || return
  local f s d busy=0 kb
  local -a live old risky
  for f in $HOME/.claude/sessions/*.json; do
    s=$(<$f)
    [[ $s =~ '"pid": *([0-9]+)' ]] && kill -0 $match[1] 2>/dev/null || continue
    [[ $s =~ '"sessionId": *"([^"]+)"' ]] && live+=($match[1])
  done
  for d in $CLAUDE_TMP/*/*(/); do
    [[ ${d:t} =~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' ]] && (( ! ${live[(Ie)${d:t}]} )) || continue
    agent_idle $d $d/* && ! untouchable $d || continue
    busy_in $d && { (( busy++ )); continue }
    if git_work_inside $d; then risky+=($d); else old+=($d); fi
  done
  (( busy )) && skip agents "kept $busy ended Claude Code session temp folder(s) a process still works in"
  if (( $#old )); then
    kb=$(kb_of $old)
    (( kb >= 10240 )) && { CLAUDE_TMP_GONE+=($old); add_item agents "Claude Code temp files of ended sessions (${#old})" $kb rm \
      "${(F)old}" "scratchpads, task output and pasted images; transcripts stay in ~/.claude" }
  fi
  (( $#risky )) || return
  CLAUDE_TMP_GONE+=($risky)
  add_item agents "Claude Code temp files with unsaved git work (${#risky})" $(kb_of $risky) rm "${(F)risky}" \
    "a repo or worktree in them has uncommitted changes or unpushed commits" review
}

ignored_keepers() {  # worktree -> reply: ignored files that aren't build output
  local e p
  reply=()
  for e in ${(0)"$(git -C $1 --no-optional-locks status --porcelain --ignored -z 2>/dev/null)"}; do
    [[ $e == '!! '* ]] || continue
    p=${${e#'!! '}%/}
    [[ ${p:t} == (${(~j:|:)REGEN_NAMES}) ]] && continue
    [[ -d $1/$p ]] && is_artifact $1/$p && continue
    reply+=($p)
  done
}

worktree_safe() {  # worktree
  local out
  out=$(git -C $1 --no-optional-locks status --porcelain 2>/dev/null) && [[ -z $out ]] || return 1
  git -C $1 symbolic-ref -q HEAD >/dev/null && return 0
  [[ -n $(git -C $1 for-each-ref --contains HEAD --count=1 --format=x refs/heads refs/remotes refs/tags 2>/dev/null) ]]
}

agent_worktrees() {
  local root f e wt main b age tool flag note cmd kept=0 n=0
  local -a entries cmds names
  local -A seen stale blocked
  (( $#PROJECT_ROOTS )) || detect_project_roots
  for root in $PROJECT_ROOTS; do entries+=($root{,/*,/*/*,/*/*/*}/.git/worktrees/*(/)); done
  for f in $HOME/{.codex/worktrees,.cursor/worktrees,conductor/workspaces}/*{,/*}/.git(.); do
    e=$(<$f); e=${e#gitdir: }
    [[ $e == /* ]] || e=${f:h}/$e
    entries+=(${e:a})
  done
  for e in $entries; do
    [[ -z ${seen[$e]} && -r $e/gitdir && ${e:h:h:t} == .git ]] || continue
    seen[$e]=1
    wt=$(<$e/gitdir)
    [[ $wt == /* ]] || wt=$e/$wt
    wt=${wt:a:h} main=${e:h:h:h}
    [[ -e $wt ]] && wt=${wt:A}
    if [[ ! -e $wt ]] || inside $wt $CLAUDE_TMP_GONE; then
      if path_matches $wt $AGENT_WORKTREES $TEMP_DIRS && ! untouchable $wt; then (( stale[$main]++ )); else blocked[$main]=1; fi
      continue
    fi
    untouchable $wt || [[ -e $e/locked ]] && continue
    agent_idle $e/HEAD $e/index $e/logs/HEAD || continue
    age=$REPLY
    agent_tool $wt; tool=$REPLY
    if ! worktree_safe $wt; then
      [[ -n $tool ]] || continue
      (( kept++ ))
      build_folders $wt
      (( $#reply )) || continue
      AGENT_WT+=($wt)
      add_item agents "Build folders in $tool worktree ${main:t}/${wt:t}" $(kb_of $reply) rm "${(F)reply}" \
        "uncommitted work stays · ${(j:, :)${(@)reply#$wt/}} · untouched ${age}d" "" @busy:$wt
      continue
    fi
    flag= note=
    [[ -n $tool ]] || { tool=Git flag=review note="not in an agent's folder · " }
    ignored_keepers $wt
    (( $#reply )) && { flag=review note+="holds ignored files git would delete: ${(j:, :)reply[1,5]}${reply[6]:+, …} · " }
    b=$(git -C $wt symbolic-ref -q --short HEAD)
    if [[ -f $wt/.gitmodules ]]; then
      cmd="[[ -z \$(git -C ${(q)wt} status --porcelain) ]] || { print 'changed since the scan, kept'; exit 1 }; "
      cmd+="git -C ${(q)main} worktree remove --force ${(q)wt}"
    else
      cmd="git -C ${(q)main} worktree remove ${(q)wt}"
    fi
    AGENT_WT+=($wt)
    add_item agents "$tool worktree ${main:t}/${wt:t}" $(kb_of $wt) cmd $cmd \
      "$note${b:+branch $b stays · }no uncommitted work · untouched ${age}d" "$flag" @busy:$wt
  done
  (( kept )) && skip agents "kept $kept idle agent worktree(s) with uncommitted work or commits on no branch"
  for main in ${(k)stale}; do
    [[ -n ${blocked[$main]} ]] && continue
    cmds+=("git -C ${(q)main} worktree prune") names+=(${main:t})
    (( n += stale[$main] ))
  done
  (( n )) && add_item agents "Stale git worktree entries ($n)" 0 cmd "${(j:; :)cmds}" \
    "worktree folders already gone · tidies ${(j:, :)${(@o)names}}"
}

agent_clones() {
  local d
  local -a old
  for d in $HOME/.codex/.tmp/plugins-clone-*(/) $HOME/.claude/plugins/cache/temp_git_*(/); do
    agent_idle $d && ! untouchable $d && old+=($d)
  done
  (( $#old )) || return
  local kb=$(kb_of $old)
  (( kb >= 10240 )) && add_item agents "Unfinished plugin downloads" $kb rm "${(F)old}" \
    "temporary clones from interrupted Claude Code or Codex plugin updates"
}

collect_agents() {
  progress "Looking at what AI agents left behind…"
  agent_claude_temp
  agent_worktrees
  agent_clones
}
