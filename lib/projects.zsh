# makleen: build folders in projects that have not been used lately. Sourced by the makleen entry script.

ARTIFACT_NAMES=(node_modules .next .nuxt .svelte-kit .turbo .parcel-cache .angular .expo
  .venv venv env Pods build .cxx .gradle target .dart_tool .terraform)
FIND_NAMES=()
for n in $ARTIFACT_NAMES; do FIND_NAMES+=(-name $n -o); done
FIND_NAMES[-1]=()
unset n

# A folder only counts as regenerable when the build system that produces it sits right next to it;
# matching on the name alone would also hit source folders called build/ or env/.
is_artifact() {
  local d=$1 p=${1:h}
  local -a tf
  case ${d:t} in
    node_modules|.next|.nuxt|.svelte-kit|.turbo|.parcel-cache|.angular|.expo) [[ -f $p/package.json ]] ;;
    .venv|venv|env) [[ -f $d/pyvenv.cfg ]] ;;
    Pods)           [[ -f $p/Podfile ]] ;;
    build)          [[ -f $p/build.gradle || -f $p/build.gradle.kts || -f $p/pubspec.yaml || ( ${p:t} == ios && -f $p/Podfile ) ]] ;;
    .cxx|.gradle)   [[ -f $p/build.gradle || -f $p/build.gradle.kts || -f $p/settings.gradle || -f $p/settings.gradle.kts ]] ;;
    target)         [[ -f $p/Cargo.toml || -f $p/pom.xml ]] ;;
    .dart_tool)     [[ -f $p/pubspec.yaml ]] ;;
    .terraform)     tf=($p/*.tf); (( $#tf )) ;;
    *) return 1 ;;
  esac
}

# Build folders under a folder, NUL-separated; a folder only named like one is searched like any other.
build_candidates() {  # dir [find options]
  local d
  find "$@" \( -name .git -o -path $HOME/Library \) -prune -o -type d \( $FIND_NAMES \) -prune -print0 2>/dev/null |
  while IFS= read -r -d '' d; do
    if is_artifact $d; then print -rN -- $d; else build_candidates $d -mindepth 1; fi
  done
}

restore_hint() {  # artifact project
  local d=$1 p=${1:h} proj=$2 dir
  case ${d:t} in
    node_modules)
      for dir in $p $proj; do
        [[ -f $dir/pnpm-lock.yaml ]] && { print "pnpm install"; return }
        [[ -f $dir/yarn.lock ]] && { print "yarn install"; return }
        [[ -f $dir/bun.lockb || -f $dir/bun.lock ]] && { print "bun install"; return }
      done
      print "npm install" ;;
    .venv|venv|env)
      if [[ -f $p/uv.lock ]]; then print "uv sync"
      elif [[ -f $p/poetry.lock ]]; then print "poetry install"
      else print "recreate ${d:t} + pip install"; fi ;;
    Pods)       print "pod install" ;;
    target)     [[ -f $p/Cargo.toml ]] && print "cargo build" || print "mvn package" ;;
    .dart_tool) print "flutter pub get" ;;
    .terraform) print "terraform init" ;;
    *)          print "rebuilds on next build" ;;
  esac
}

project_root() {  # nearest ancestor with .git, else the artifact's parent
  local d=${1:h}
  while [[ $d != / && $d != $HOME ]]; do
    [[ -e $d/.git ]] && { REPLY=$d; return }
    d=${d:h}
  done
  REPLY=${1:h}
}

typeset -A PROJ_ACTIVE
last_activity() {  # project -> epoch of the latest sign of use
  local proj=$1 t=0 x gitdir f
  [[ -n ${PROJ_ACTIVE[$proj]} ]] && { REPLY=${PROJ_ACTIVE[$proj]}; return }
  if [[ -e $proj/.git ]]; then
    x=$(git -C $proj log -1 --format=%ct 2>/dev/null); (( x > t )) && t=$x
    gitdir=$(git -C $proj rev-parse --absolute-git-dir 2>/dev/null)
    # HEAD's reflog moves on commit, checkout, pull and rebase, not on the IDE's background git status
    [[ -f $gitdir/logs/HEAD ]] && { x=$(zstat +mtime $gitdir/logs/HEAD); (( x > t )) && t=$x }
    if (( EPOCHSECONDS - t >= INACTIVE_DAYS * 86400 )); then  # edits not committed yet
      f=$(find $proj \( -name .git -o $FIND_NAMES \) -prune -o -type f ! -name .DS_Store -mtime -$INACTIVE_DAYS -print -quit 2>/dev/null)
      [[ -n $f ]] && { x=$(zstat +mtime $f); (( x > t )) && t=$x }
    fi
  fi
  if (( t == 0 )); then  # no git history: newest file near the top of the project
    x=$(find $proj -maxdepth 3 \( -name .git -o $FIND_NAMES \) -prune -o -type f ! -name .DS_Store -print0 2>/dev/null |
        xargs -0 stat -f %m 2>/dev/null | sort -n | tail -1)
    t=${x:-0}
  fi
  PROJ_ACTIVE[$proj]=$t
  REPLY=$t
}

is_protected() { path_matches $1 $PROTECT }

# Folders in ~ holding at least two git repos within three levels. Desktop, Documents and Downloads
# are skipped because touching them makes macOS ask for permission; add them to PROJECT_ROOTS yourself.
detect_project_roots() {
  local d
  local -a gits
  for d in $HOME/*(/); do
    [[ ${d:t} == (Library|Applications|Desktop|Documents|Downloads|Movies|Music|Pictures|Public) ]] && continue
    gits=($d/.git $d/*/.git $d/*/*/.git $d/*/*/*/.git)
    (( $#gits >= 2 )) && PROJECT_ROOTS+=($d)
  done
}

collect_projects() {
  local root d proj rel kb t x age hint
  local -a parts
  typeset -A p_kb p_paths p_age p_kinds p_hints p_root a_dirs a_root
  (( $#PROJECT_ROOTS )) || detect_project_roots
  (( $#PROJECT_ROOTS )) || { skip projects "no project folders found; set PROJECT_ROOTS in $CONFIG_FILE"; return }
  for root in $PROJECT_ROOTS; do
    [[ -d $root ]] || continue
    progress "Scanning projects in ${root/#$HOME/$TILDE}…"
    build_candidates $root |
    while IFS= read -r -d '' d; do
      is_artifact $d && ! untouchable $d && ! inside $d $AGENT_WT || continue
      project_root $d; proj=$REPLY
      is_protected $proj && continue
      rel=${d#$proj/}
      # anything with committed files inside is part of the project, not a build artifact
      [[ -e $proj/.git && -n $(git -C $proj ls-files -- $rel 2>/dev/null | head -n1) ]] && continue
      last_activity $proj; t=$REPLY
      x=$(zstat +mtime $d); (( x > t )) && t=$x  # a fresh install or build also counts as use
      parts=($d)
      [[ ${d:t} == .terraform ]] && parts=($d/(providers|modules|plugins)(N/))
      (( $#parts )) || continue
      kb=$(kb_of $parts)
      age=$(( (EPOCHSECONDS - t) / 86400 ))
      if (( age < INACTIVE_DAYS )); then
        (( ACTIVE_KB += kb ))
        a_dirs[$proj]+=$d$'\n' a_root[$proj]=$root
        continue
      fi
      p_kb[$proj]=$(( ${p_kb[$proj]:-0} + kb ))
      p_paths[$proj]+=${(F)parts}$'\n'
      p_age[$proj]=$age
      p_root[$proj]=$root
      p_kinds[$proj]+="$rel, "
      hint=$(restore_hint $d $proj)
      [[ ${p_hints[$proj]} == *"$hint, "* ]] || p_hints[$proj]+="$hint, "
    done
  done
  local label
  for proj in ${(k)p_kb}; do
    label=${proj#${p_root[$proj]}/}
    [[ $label == $proj ]] && label=${proj:t}
    add_item projects $label ${p_kb[$proj]} rm "${p_paths[$proj]%$'\n'}" \
      "idle ${p_age[$proj]}d · restore: ${p_hints[$proj]%, } · ${p_kinds[$proj]%, }" "" @busy:$proj
  done
  for proj in ${(k)a_dirs}; do
    progress "Looking for stale builds in ${proj/#$HOME/$TILDE}…"
    active_builds $proj ${a_root[$proj]} ${(f)a_dirs[$proj]}
  done
}

# Build folders of projects in use: what cargo would rebuild anyway is preselected, whole builds are optional.
active_builds() {  # project root dir...
  local proj=$1 label=${1#$2/} d p kb guard=@build:$1
  local -a targets out release tf
  shift 2
  [[ $label == $proj ]] && label=${proj:t}
  for d in "$@"; do
    case ${d:t} in
      target)     [[ -f ${d:h}/Cargo.toml ]] && targets+=($d) ;;
      build|.cxx) out+=($d) ;;
      .terraform) tf+=($d/(providers|modules|plugins)(N/)) ;;
    esac
  done
  for d in $targets; do
    for p in $d/{*/,*/*/}.fingerprint(N/:h); do
      if [[ ${p:t} == debug ]]; then out+=($p); else release+=($p); fi
    done
  done
  if (( $#targets )); then
    rust_stale $targets
    kb=$(kb_of $reply)
    if (( kb >= 10240 )); then
      add_item projects "$label: stale Rust build files" $kb cmd "clean_rust_stale ${(j: :)${(@q)targets}}" \
        "$REPLY unit(s) whose sources changed since they were built, incremental caches unused 7d · cargo rebuilds them anyway" "" $guard
      (( ACTIVE_KB -= kb ))
    fi
  fi
  kb=$(kb_of $out)
  (( kb >= 102400 )) && add_item projects "$label: build output" $kb rm "${(F)out}" \
    "the next build starts from scratch; release builds stay · ${(j:, :)${(@)out#$proj/}}" optional $guard
  kb=$(kb_of $release)
  (( kb >= 102400 )) && add_item projects "$label: Rust release builds" $kb rm "${(F)release}" \
    "slow to build again, cross-compiled ones most · ${(j:, :)${(@)release#$proj/}}" optional $guard
  kb=$(kb_of $tf)
  (( kb >= 102400 )) && add_item projects "$label: Terraform providers" $kb rm "${(F)tf}" \
    "terraform init downloads them again; state and the selected workspace stay" optional $guard
}

# Cargo units whose own sources changed after they were built, and incremental caches unused for 7 days.
rust_stale() {  # target dir... -> reply: their files, REPLY: unit count
  local t prof f line s n=0
  local -a out built x newest
  local -A dead
  for t in "$@"; do
    for prof in $t/{*/,*/*/}.fingerprint(N/:h); do
      dead=()
      for f in $prof/deps/*-[0-9a-f](#c16).d(N); do
        zstat -A built +mtime -- $f 2>/dev/null && (( EPOCHSECONDS - built[1] >= 21600 )) || continue
        IFS= read -r line < $f || continue
        line=${${line#*: }//\\ /$'\1'}
        for s in ${=line}; do
          s=${s//$'\1'/ }
          [[ $s == /* ]] || s=${t:h}/$s
          [[ $s == */.cargo/(registry|git)/* || $s == */.rustup/* ]] && continue
          zstat -A x +mtime -- $s 2>/dev/null && (( x[1] <= built[1] )) && continue
          dead[${${f:t:r}##*-}]=1
          break
        done
      done
      if (( $#dead )); then
        (( n += $#dead ))
        for f in $prof/deps/*(N) $prof/.fingerprint/*(N); do
          s=${${f:t}%%.*}
          [[ -n ${dead[${s##*-}]} ]] && out+=($f)
        done
      fi
      for f in $prof/incremental/*(N/); do
        newest=($f/*(Nom[1]))
        zstat -A x +mtime -- ${newest[1]:-$f} 2>/dev/null && (( EPOCHSECONDS - x[1] >= 7 * 86400 )) && out+=($f)
      done
    done
  done
  reply=($out) REPLY=$n
}

clean_rust_stale() {  # target dir...
  local p n
  rust_stale "$@"
  n=$REPLY
  for p in $reply; do safe_path $p && rm -rf -- $p; done
  print -r -- "removed $n stale unit(s) and ${#${(@M)reply:#*/incremental/*}} idle incremental cache(s)"
}

build_folders() {  # dir -> reply: build folders inside it that git doesn't track
  local d
  reply=()
  build_candidates $1 |
  while IFS= read -r -d '' d; do
    untouchable $d && continue
    [[ -n $(git -C $1 ls-files -- ${d#$1/} 2>/dev/null | head -n1) ]] && continue
    reply+=($d)
  done
}
