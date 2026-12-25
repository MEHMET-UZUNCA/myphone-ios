#!/bin/bash
# Wakes the app up like the PBX does through Apple, when it is closed or in background (see PushCallManager.onTestPush).
# Must run after MyPhoneUITests, which logs in. Usage: test_push.sh <simulator id> <pbx.log> <app.log>
ID=$1; LOG=$2; APPLOG=$3; APP=com.rockshotel.myphone; FAILED=0; MODE=push; mkdir -p out
shot() { xcrun simctl io "$ID" screenshot "out/$1.png" >/dev/null 2>&1; }
push() { # id, action, delay before the action, more
  echo "      $(date +%T) load: $(sysctl -n vm.loadavg 2>/dev/null), $(sysctl -n hw.ncpu 2>/dev/null) processors"
  N=$1; payload "$@"
  if [ "$MODE" = push ]; then xcrun simctl push "$ID" $APP push.json
  else # Simulator doesn't deliver background pushes: starts the closed app with the payload, then hides it
    SIMCTL_CHILD_MYPHONE_TEST_PUSH=$(cat push.json) xcrun simctl launch --terminate-running-process "$ID" $APP
    for _ in $(seq 60); do grep -qF "Incoming call [$1] announced" "$APPLOG" && break; sleep .5; done
    [ "$5" = displayed ] || { xcrun simctl launch "$ID" com.apple.mobilesafari >/dev/null; }
  fi
}
payload() {
  cat > push.json <<JSON
{"aps":{"content-available":1},"myphone":{"id":"$1","extension":"201","number":"210","name":"Ayşe Yılmaz","test":"$2","after":$3$4}}
JSON
}
expect() { # text, seconds
  for _ in $(seq "$2"); do grep -qF "$1" "$LOG" && { echo "PASS  $1"; return 0; }; sleep 1; done
  echo "FAIL  $1 ($(date +%T))"; FAILED=1; return 1
}
background() { xcrun simctl launch "$ID" com.apple.mobilesafari >/dev/null; sleep "$1"; }

# The computer is overloaded for minutes once the simulator has started (load of 400 with 3 processors), delays mean nothing then
load() { sysctl -n vm.loadavg | awk '{print int($2)}'; }
calm() { # seconds
  for _ in $(seq $(($1 / 10))); do [ "$(load)" -lt 12 ] && break; sleep 10; done
  echo "      $(date +%T) load is $(load)"
}
ps -Aro pcpu,comm | head -8
calm 1200

echo "=== 1. App is closed, call is answered"
xcrun simctl terminate "$ID" $APP; sleep 2
push 1001 answer 4 ',"token":"'$(printf 'ab%.0s' $(seq 32))'"'
if ! expect "WAKE 1001 registered" 25; then
  echo "Not launched by the background push"
  FAILED=0; MODE=launch; push 1011 answer 4 ',"token":"'$(printf 'ab%.0s' $(seq 32))'"'
fi
expect "WAKE $N registered" 25; expect "WAKE $N <- SIP/2.0 180" 10; expect "WAKE $N <- SIP/2.0 200" 15; shot push-1
expect "WAKE $N RTP received" 35; expect "TOKEN OK dev abababab" 5

echo "=== 2. App is in background, call is answered before the PBX sends it"
calm 180
sleep 3; xcrun simctl launch "$ID" $APP >/dev/null; sleep 6; background 12
push 1005 answer 1
expect "WAKE 1005 registered" 20; expect "WAKE 1005 <- SIP/2.0 200" 15; expect "WAKE 1005 RTP received" 35; shot push-2

echo "=== 3. App is in background, call is declined"
calm 180
sleep 12; push 1002 decline 5
expect "WAKE 1002 <- SIP/2.0 180" 20; expect "WAKE 1002 <- SIP/2.0 603" 15

echo "=== 4. Call is declined before the PBX sends it"
calm 180
sleep 8; push 1015 decline 1
expect "WAKE 1015 <- SIP/2.0 603" 25

echo "=== 5. Caller has hung up in the meantime, then another call is received"
calm 180
sleep 8; push 1009 answer 1
expect "WAKE 1009 registered" 20; sleep 9; shot push-5
push 1004 answer 3
expect "WAKE 1004 <- SIP/2.0 200" 25; expect "WAKE 1004 RTP received" 35

echo "=== 6. App is displayed when it is called"
calm 180
sleep 5; xcrun simctl launch "$ID" $APP >/dev/null; sleep 6; push 1006 answer 3 '' displayed
expect "WAKE 1006 <- SIP/2.0 200" 20; expect "WAKE 1006 RTP received" 35; shot push-6
exit $FAILED
