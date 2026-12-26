#!/bin/bash
# TRIAL, never merge. QA-462 on GitHub: reds = red on the six commits with the tests before each fix, then HearthCore green on the fix;
# breaks = green on the fix, then sixteen planted breaks. Made from qa462-final.sh (80bf914d): same commits, tests, expectations and breaks.
# It changes branches, so it runs from a copy outside the checkout. Exit 0 only if every step ended as expected.
PART=$1; case "$PART" in reds|breaks) ;; *) echo "reds|breaks"; exit 2 ;; esac
W=$GITHUB_WORKSPACE; O=$RUNNER_TEMP/qa462; B=$RUNNER_TEMP/kit-build; mkdir -p "$O"; BAD=0; STEPS=0; REDS=0; GREENS=0; CODE=
RED=2dbfa0a1e997ecb24e1ea6a846a9e57d5c7d5710; RED2=28cc06408589014f3bb8dd94cca090b07c7bff79; RED3=8f25c401f7873dada7faab7bb94b574fd7e2f78a; RED4=d989d667db8c9f6a13245559925b9f9478f032f2; RED5=8aa4b6f0ab7adacbddb1256e24111c4e70ccb312; RED6=69efe6021c8c66e7b7880ca85fb839492a8ffe76; FIX=94b58d1dadbd459372f8e116653590c0b4878071; CORE=57b324533c7ea7cad782e39e9603cc61e4711a9d
C=$RUNNER_TEMP/core-build
H=HearthKit/Sources/HearthKit/ArmHandoff.swift; S=HearthKit/Sources/HearthKit/HaStateStore+Progress.swift; L=HearthKit/Sources/HearthKit/AlarmProgressTimeline.swift
K=HearthKit/Sources/HearthKit/AlarmNewKeys.swift; Y=HearthKit/Sources/HearthKit/ArmSafetyRetry.swift; X=HearthKit/Sources/HearthKit/AlarmCommand.swift; Z=HearthKit/Sources/HearthKit/AlarmStoredSnapshot.swift
A=Shared/AlarmActionRuntime.swift; N=HearthCore/Sources/HearthCore/HaClient.swift
cd "$W" || exit 1
[ -z "$(git status --porcelain)" ] || { echo "checkout not clean"; exit 1; }
t() { # name, seconds, filter, package (HearthKit if none); a step cut by its time limit counts as not run and ends the script
  echo "== $1 $(date +%T) at $(git rev-parse HEAD)"; STEPS=$((STEPS+1))
  local p=${4:-HearthKit} b=$B; [ "$p" = HearthCore ] && b=$C
  perl -e 'alarm shift; exec @ARGV' 900 swift test --package-path "$p" --scratch-path "$b" --filter "$3" > "$O/$1.log" 2>&1 < /dev/null
  local code=$?; CODE=$code; echo "$1 exit $code $(date +%T)"
  if [ $code -ge 128 ]; then echo "$1 CUT OR KILLED: not run"; exit 5; fi
  grep -E "error:|Fatal|Test run with" "$O/$1.log" | cut -c1-260 | head -12
  grep -E "Executed [0-9]+ tests?, with" "$O/$1.log" | tail -1      # XCTest's own total
}
green() { # both kinds of test: exit 0, Swift Testing passed, and no XCTest failed
  [ "$CODE" = 0 ] && grep -qE "Test run with .* passed" "$O/$1.log" && ! grep -qE "Executed [0-9]+ tests?, with [1-9][0-9]* failure" "$O/$1.log" \
    && { echo "$1: green as expected"; GREENS=$((GREENS+1)); return 0; }
  echo "$1: GREEN NOT AS EXPECTED, stop"; exit 3
}
failed() { grep -E '^.*Test ("[^"]*"|[A-Za-z_]+\(.*\)) .*failed after' "$O/$1.log" | sed -E 's/^[^"]*"([^"]*)".*/\1/' | cut -c1-60 | sort; }
want() { # name, then the beginnings of the tests that must be red, no other
  local n=$1; shift; local w; w=$(printf '%s\n' "$@" | sort); local f; f=$(failed "$n"); echo "$f"
  grep -q "Test run with .* failed after" "$O/$n.log" || { echo "$n: NO COMPLETE RUN"; BAD=$((BAD+1)); return 1; }
  local ok=1; [ "$(wc -l <<<"$f")" = "$(wc -l <<<"$w")" ] || ok=0
  while IFS=$'\t' read -r a b; do [[ -n "$b" && "$a" == "$b"* ]] || ok=0; done < <(paste <(echo "$f") <(echo "$w"))
  [ $ok = 1 ] && { echo "$n: red as expected"; REDS=$((REDS+1)); } || { echo "$n: NOT AS EXPECTED"; BAD=$((BAD+1)); return 1; }
}
plant() { # file, from, to: exactly one line changes
  sed -i '' "s/$2/$3/" "$1"; [ "$(git diff --numstat | awk '{print $1"-"$2}')" = 1-1 ] || { echo "break not planted"; exit 4; }; }
SLOW="A home that holds its answer back"; UNSENT="Until the Arm has gone out"; CANCEL="iOS ends the action before the send"
BEFORE="iOS ends Hearth before the send"; AFTER="iOS stops Hearth after the send"; DISARM="A Disarm is never settled"
LOOKS="The looks after an Arm"; WIRE="Only an Arm is handed over"; ASKED="Whoever asks is told once"; TOLD="The system says when"
EXIT="iOS stops Hearth and the exit delay"; ALERT="The read doesn't take away"; LOOKX="A look that shows the exit delay"; PAUSE="iOS paused Hearth"
SECOND="Arm, then a second tap"; WAY="Disarm that comes by way"; SIREN="A siren in those seconds"
FOLLOW="The card's read ends the Arm on the exit delay"; DIM="Disarm is dimmed until 4 s"; DSIREN="A siren that starts while"; NOTIME="iOS gives no extra time"; OTHER="Someone else has armed"
b() { git checkout -q -- HearthCore HearthKit Shared; }
if [ "$PART" = reds ]; then
git checkout -q --detach $RED || exit 1
t qa462-red 420 ArmHandoffTests
want qa462-red "$SLOW" "$AFTER" "$LOOKS" "$WIRE" || exit 2
# CORE and the commit before it changed two test files only: one closure without a type didn't compile, and the stand-in server
# answered the Arm instead of dropping it, so $TOLD would be red for the wrong reason. Both are laid on top, nothing else.
R="HearthCore/Tests/HearthCoreTests/HaClientServiceTests.swift HearthCore/Tests/HearthCoreTests/URLSessionResendTests.swift"
[ "$(git diff --name-only "$CORE~2" "$CORE" | tr '\n' ' ')" = "$R " ] || { echo "the two test fixes are not alone"; exit 4; }
git diff "$CORE~2" "$CORE" | git apply; [ "$(git diff --name-only | tr '\n' ' ')" = "$R " ] && [ "$(git diff --numstat | awk '{printf $1"-"$2" "}')" = "2-1 2-2 " ] || { echo "not only the two test fixes differ"; exit 4; }
t qa462-red-core 300 bodySent HearthCore
want qa462-red-core "$ASKED" "$TOLD" || exit 2
b
git checkout -q --detach $RED2 || exit 1
t qa462-red2 420 ArmHandoffTests
want qa462-red2 "$AFTER" "$EXIT" "$ALERT" "$LOOKX" "$PAUSE" "$WIRE" || exit 2
git checkout -q --detach $RED3 || exit 1
t qa462-red3 420 ArmHandoffTests
want qa462-red3 "$AFTER" "$SECOND" "$WAY" || exit 2
git checkout -q --detach $RED4 || exit 1
t qa462-red4 420 ArmHandoffTests
want qa462-red4 "$FOLLOW" "$WIRE" || exit 2
git checkout -q --detach $RED5 || exit 1
t qa462-red5 420 ArmHandoffTests
want qa462-red5 "$DIM" "$DSIREN" "$WIRE" || exit 2
git checkout -q --detach $RED6 || exit 1
t qa462-red6 420 ArmHandoffTests
want qa462-red6 "$NOTIME" "$WIRE" || exit 2
git checkout -q --detach $FIX || exit 1
t qa462-green-core 300 'HaClient|URLSessionResend|HaAuth' HearthCore
green qa462-green-core
else
git checkout -q --detach $FIX || exit 1
t qa462-green 420 'Arm|Alarm|Disarm|Lock|Goodnight|WidgetProgress|LastLook|LateWarning|NoticeStays|StepRe|StepSafety|KeyTouch|CpPending'
green qa462-green
# 1 the system's word that the request has gone out is thrown away
plant $N 'totalBytesSent >= totalBytesExpectedToSend { report() }' 'totalBytesSent < 0 { report() }'
t qa462-mute 240 bodySent HearthCore; want qa462-mute "$TOLD"; b
# 2 the action ends at once, before the Arm has gone out (only the two tests that this decides without a race)
plant $H '        let over = await withTaskCancellationHandler {' '        tell.yield(false); let over = await withTaskCancellationHandler {'
t qa462-early 240 'ArmHandoffTests\/(notSentYet|cancelledBeforeTheSend)'; want qa462-early "$UNSENT" "$CANCEL"; b
# 3 the card's early read ends the Arm on any state with a Disarm
plant $S 'let requestOver = reading.checkedAt >= sent.addingTimeInterval(armRequestOver)' 'let requestOver = true'
t qa462-anystate 240 ArmHandoffTests; want qa462-anystate "$AFTER"; b
# 4 a reading from before the send counts
plant $S 'let sent = operation.dispatchedAt, reading.checkedAt > sent,' 'let sent = operation.dispatchedAt,'
t qa462-oldread 240 ArmHandoffTests; want qa462-oldread "$AFTER"; b
# 5 an Arm that was never sent is settled too
plant $S 'let sent = operation.dispatchedAt, reading.checkedAt > sent,' 'let sent = operation.dispatchedAt ?? Optional(operation.startedAt), reading.checkedAt > sent,'
t qa462-unsent 240 ArmHandoffTests; want qa462-unsent "$BEFORE"; b
# 6 a Disarm gets the early read
plant $L 'if AlarmAction(rawValue: alarm.action)?.isArm == true, let sent = alarm.dispatchedAt {' 'if let sent = alarm.dispatchedAt {'
t qa462-disarm 240 ArmHandoffTests; want qa462-disarm "$DISARM"; b
# 7 only the app: every look asks for a redraw again
plant $A 'if armSent == nil || changed {' 'if armSent == nil || !changed {'
t qa462-app 240 ArmHandoffTests; want qa462-app "$WIRE"; b
# 8 no read 20 s after the send
plant $L 'armEarlyReadAfter), sent.addingTimeInterval(armLateReadAfter)\]' 'armEarlyReadAfter)]'
t qa462-late 240 ArmHandoffTests; want qa462-late "$AFTER"; b
# 9 a look that shows the exit delay doesn't end the Arm
plant $X 'if endsWhileArming, observed.state == "arming" {' 'if endsWhileArming, observed.state == "never" {'
t qa462-look 240 ArmHandoffTests; want qa462-look "$LOOKX"; b
# 10 a Disarm at the wall during a pause isn't noticed (QA-529)
plant $Y 'return now != since' 'return now < since'
t qa462-pause 240 ArmHandoffTests; want qa462-pause "$PAUSE"; b
# 11 Disarm takes a tap 2 s after the Arm's
plant $K 'ownArmHolds: TimeInterval = 4' 'ownArmHolds: TimeInterval = 2'
t qa462-second 240 ArmHandoffTests; want qa462-second "$SECOND" "$WAY" "$DIM" "$OTHER"; b
# 12 the 4 s hold a Disarm back in a siren too
plant $K 'AlarmAction.disarm.rawValue, !goingOff, let arm' 'AlarmAction.disarm.rawValue, let arm'
t qa462-siren 240 ArmHandoffTests; want qa462-siren "$SIREN" "$DSIREN" "$OTHER"; b
# 13 an Arm the card's read ended counts as a plain failure, not as "may have gone through"
plant $S 'operation.sendUncertain = true   \/\/ as far as' 'operation.sendUncertain = false   \/\/ as far as'
t qa462-certain 240 ArmHandoffTests; want qa462-certain "$EXIT" "$FOLLOW"; b
# 14 who follows it doesn't settle its alert
plant $Y 'await notifier.settle(reading, scope: scope, store: store)' '_ = notifier'
t qa462-follow 240 ArmHandoffTests; want qa462-follow "$FOLLOW"; b
# 15 Disarm looks ready while it takes no tap
plant $Z 'card.disarmDimmed = true' 'card.disarmDimmed = false'
t qa462-dimmed 240 ArmHandoffTests; want qa462-dimmed "$DIM" "$DSIREN" "$OTHER"; b
# 16 the action ends though iOS gave no extra time
plant $H 'if await handedOff(task) { return false }' '_ = await handedOff(task); return false'
t qa462-notime 240 ArmHandoffTests; want qa462-notime "$NOTIME"; b
fi
[ "$PART" = reds ] && WANT=7 || WANT=16
echo "QA462-$PART: $STEPS steps, red as expected $REDS of $WANT, green as expected $GREENS of 1, not as expected $BAD"
[ $BAD = 0 ] && [ $REDS = $WANT ] && [ $GREENS = 1 ]
