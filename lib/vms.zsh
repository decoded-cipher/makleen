# makleen: virtual machines: disk space they hold on to, and VMs and images nothing uses. Sourced by the makleen entry script.

# Lima: space running VMs already freed, and stopped VMs nobody started in a while.
vm_lima() {
  has limactl || return
  local line name vstatus dir used alloc age
  local -a f newest
  for line in ${(f)"$(limactl list --format '{{.Name}}|{{.Status}}|{{.Dir}}' 2>/dev/null </dev/null)"}; do
    f=("${(@s:|:)line}")
    name=$f[1] vstatus=$f[2] dir=$f[3]
    [[ -d $dir ]] && ! untouchable $dir || continue
    case $vstatus in
      Running)
        alloc=$(kb_of $dir/(disk|diffdisk)(N))
        used=$(limactl shell --workdir / $name df -kP 2>/dev/null </dev/null | awk '
          NR > 1 { src[NR] = $1; use[NR] = $3; if ($6 == "/") root = $1 }
          END { sub(/p?[0-9]+$/, "", root)
                for (i in src) if (root != "" && index(src[i], root) == 1 && !seen[src[i]]++) s += use[i]
                print s + 0 }')
        (( used > 0 && alloc - used >= 1048576 )) || continue
        add_item vms "Lima VM $name: space it already freed" $(( alloc - used )) cmd \
          "limactl shell --workdir / ${(q)name} sudo sh -c 'sync; fstrim -av; sleep 5; fstrim -av'" \
          "trims the VM's disk so macOS gets back what the VM deleted; nothing inside changes" "" @lima:$name
        item_id vms "lima $name trim"; I_ID[-1]=$REPLY
        ;;
      Stopped)
        newest=($dir/(disk|diffdisk|basedisk|ha.stdout.log|ha.stderr.log|serialv.log)(Nom[1]))
        (( $#newest )) || continue
        age=$(( (EPOCHSECONDS - $(zstat +mtime $newest[1])) / 86400 ))
        (( age >= INACTIVE_DAYS )) || continue
        add_item vms "Lima VM $name, unused ${age}d" $(kb_of $dir) cmd "limactl delete ${(q)name}" \
          "deletes the VM and everything inside it" optional
        item_id vms "lima $name"; I_ID[-1]=$REPLY
        ;;
    esac
  done
}

lima_busy() {  # vm -> REPLY
  local line
  for line in ${(f)"$(ps -axo command=)"}; do
    [[ $line == (*/|)limactl\ shell\ * && " ${line#*limactl shell } " == *" $1 "* ]] && { REPLY="limactl shell"; return 0 }
  done
  return 1
}

android_sdk() {  # -> REPLY
  local d
  for d in $ANDROID_HOME $ANDROID_SDK_ROOT $HOME/Library/Android/sdk; do
    [[ -d $d/system-images ]] && { REPLY=${d%/}; return 0 }
  done
  return 1
}

vm_android() {
  local f p sdk kb
  local -a avds snaps used unused
  avds=($HOME/.android/avd/*.avd(/))
  for f in $HOME/.android/avd/*.ini; do
    p=$(sed -n 's/^path=//p' $f 2>/dev/null)
    [[ -d $p ]] && avds+=($p)
  done
  avds=(${(u)avds})
  snaps=($^avds/snapshots/default_boot(N/))
  for p in $snaps; do untouchable $p && snaps=(${snaps:#$p}); done
  kb=$(kb_of $snaps)
  (( kb >= 10240 )) && add_item vms "Android emulator Quick Boot snapshots (${#snaps})" $kb rm "${(F)snaps}" \
    "the next launch is a cold boot and saves a new one; snapshots you named stay" "" qemu-system
  android_sdk || return
  sdk=$REPLY
  for f in $avds; do
    p=$(sed -n 's/^image\.sysdir\.1 *= *//p' $f/config.ini 2>/dev/null)
    p=${${p%%[[:space:]]#}%/}
    [[ -n $p ]] || continue
    [[ $p == /* ]] || p=$sdk/$p
    used+=(${p:a})
  done
  for p in $sdk/system-images/*/*/*(/); do
    (( ${used[(Ie)${p:a}]} )) || untouchable $p || unused+=($p)
  done
  kb=$(kb_of $unused)
  (( kb >= 10240 )) && add_item vms "Android system images no emulator uses: ${(j:, :)${(@)unused#$sdk/system-images/}}" $kb rm \
    "${(F)unused}" "download one again in Android Studio → SDK Manager when you create an emulator with it" "" qemu-system &&
    I_ID[-1]=vms/unused-android-system-images
}

collect_vms() {
  progress "Looking at virtual machines…"
  vm_lima
  vm_android
}
