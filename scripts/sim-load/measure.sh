#!/bin/bash
# Diagnosis only (GitHub's machines, actions/runner-images#15553): one Simulator, no app, no tap. Two starts of the same one, each until the load is at
# 40 or under twice in a row, or its time is up. Every 30 s: load, memory, swap, processes, the busiest and the largest. measure.sh <variant> <out dir>
v="$1"; out="$2"; mkdir -p "$out"; f="$out/samples.txt"; low=0
note() { echo "== $(date -u +%T) $*" >> "$f"; }
brief() { perl -e 'alarm shift; exec @ARGV' "$@"; }
quiet='siri|spotlight|spindump|ReportCrash|amsengagement|triald|photoanalysis|mediaanalysis|SetStoreUpdate|softwareupdate|suggest|duetexpert|knowledge|assistant|news|weather|stocks|health|sleep|passd|remindd|homed|dataaccess|identityservices|icloud|cloudd|bird|itunes|appstore|maps|routined|tipsd|parsec|intelligence|apsd|visualintell|privatecloud|promotedcontent'
look() {
  { echo "-- $(date -u +%T) $1 load $(sysctl -n vm.loadavg | tr -d '{}') swap $(sysctl -n vm.swapusage | awk '{print $6}') processes $(ps -Ao pid= | wc -l | tr -d ' ')"
    vm_stat | awk '/free|occupied by comp|wired|Swapouts/ { printf "%s ", $0 } END { print "" }' | tr -s ' '
    ps -Aceo pcpu=,rss=,comm= -r | head -12; echo "largest:"; ps -Aceo rss=,comm= -m | head -6; } >> "$f" 2>&1
}
wait_calm() {   # wait_calm <name> <minutes>
  low=0; for i in $(seq 1 $(($2 * 2))); do
    sleep 30; look "$1"; l="$(sysctl -n vm.loadavg | awk '{print int($2)}')"; [ "$l" -le 40 ] && low=$((low + 1)) || low=0
    [ $low -lt 4 ] || { note "$1 CALM after $((i / 2)) min"; return 0; }
  done; note "$1 NOT CALM after $2 min"; return 1
}
off() {   # off <where> <command...>: every service of the list in that domain
  local where="$1" n=0 bad=0; shift
  for s in $(brief 60 "$@" launchctl list 2>/dev/null | awk '{ print $3 }' | grep -Ei "$quiet"); do
    brief 20 "$@" launchctl disable "$where/$s" > /dev/null 2>&1; brief 20 "$@" launchctl bootout "$where/$s" > /dev/null 2>&1 && n=$((n + 1)) || bad=$((bad + 1))
  done; note "$where: $n services stopped, $bad not"
}
note "variant $v image ${ImageVersion:-?} $(sysctl -n hw.ncpu) CPUs $(sysctl -n hw.memsize) $(xcodebuild -version | tr '\n' ' ') $(csrutil status)"
sudo -n mdutil -a -i off > /dev/null 2>&1; look before
if [ "$v" = host-quiet ]; then off "gui/$(id -u)"; off system sudo -n; fi
wait_calm "before the start" 5
udid="$(xcrun simctl create sim-load "iPhone 17 Pro" com.apple.CoreSimulator.SimRuntime.iOS-27-0)" || { note "no Simulator"; exit 1; }
for start in 1 2; do
  note "start $start"; t=$(date +%s); xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1; rc=$?; note "start $start: booted after $(( $(date +%s) - t )) s, exit $rc"
  if [ $start = 1 ] && [ "$v" = sim-quiet ]; then off system xcrun simctl spawn "$udid"; fi
  if [ "$v" = sim-log-off ]; then brief 60 xcrun simctl spawn "$udid" log config --mode "level:off" >> "$f" 2>&1; rc=$?; note "log level off, exit $rc"; fi
  wait_calm "start $start" $([ $start = 1 ] && echo 40 || echo 15)
  t=$(date +%s); xcrun simctl shutdown "$udid" > /dev/null 2>&1; note "start $start: shut down after $(( $(date +%s) - t )) s"
done
note OVER
