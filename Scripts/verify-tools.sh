#!/bin/bash
# Verifies every external tool Cleaner shells out to actually exists and
# responds on THIS machine's macOS version.
#
# Run before shipping a change that touches Services/. A code review can't
# catch "Apple removed this binary in the latest macOS" — only running it can.
# (That is exactly how the `periodic` task shipped broken.)
#
# Read-only: nothing here modifies the system.

set -uo pipefail

pass=0; fail=0

check_exists() {
  local path="$1" feature="$2"
  if [ -x "$path" ]; then
    printf "  \033[32m✓\033[0m %-58s %s\n" "$(basename "$path")" "$feature"
    pass=$((pass + 1))
  else
    printf "  \033[31m✗\033[0m %-58s %s\n" "$(basename "$path")" "MISSING — $feature is broken"
    fail=$((fail + 1))
  fi
}

check_runs() {
  local desc="$1"; shift
  # No `timeout` on stock macOS — run directly and capture the status.
  # Output is drained to /dev/null so a verbose tool can't wedge this script.
  local status=0
  "$@" >/dev/null 2>&1 || status=$?
  # Exit 1 is a legitimate "nothing to report" for several of these tools;
  # anything higher (or a launch failure) means the tool is unusable.
  if [ "$status" -le 1 ]; then
    printf "  \033[32m✓\033[0m %-58s responds\n" "$desc"
    pass=$((pass + 1))
  else
    printf "  \033[31m✗\033[0m %-58s exited %s\n" "$desc" "$status"
    fail=$((fail + 1))
  fi
}

echo ""
echo "Cleaner tool verification — macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
echo ""

echo "Binaries:"
check_exists /bin/ps                  "Performance process list"
check_exists /bin/launchctl           "Startup Items audit"
check_exists /usr/bin/tmutil          "Time Machine snapshot cleanup"
check_exists /usr/bin/mdutil          "Reindex Spotlight"
check_exists /usr/bin/dscacheutil     "Flush DNS cache"
check_exists /usr/bin/killall         "Restart Finder & Dock"
check_exists /usr/bin/atsutil         "Rebuild font caches"
check_exists /usr/sbin/diskutil       "Verify startup disk"
check_exists /usr/bin/defaults        "Preference cleanup on uninstall"
check_exists /usr/bin/sfltool         "Modern login-item detection"
check_exists /usr/bin/osascript       "All admin-privileged actions"
check_exists /usr/sbin/purge          "Free inactive memory"
check_exists "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister" \
                                      "Rebuild Launch Services"

echo ""
echo "Behaviour:"
check_runs "ps reports processes"                 /bin/ps -Aco "pid=,comm="
check_runs "launchctl lists jobs"                 /bin/launchctl list
check_runs "tmutil reads snapshots"               /usr/bin/tmutil listlocalsnapshots /
check_runs "mdutil reports index status"          /usr/bin/mdutil -s /
check_runs "diskutil reads the boot volume"       /usr/sbin/diskutil info /

echo ""
echo "Regression guards:"
# The pipe-deadlock class: a tool emitting far more than a 64KB pipe buffer
# must still complete. This is what hung "Rebuild Launch Services".
start=$(date +%s)
bytes=$(/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -dump 2>/dev/null | wc -c | tr -d ' ')
elapsed=$(( $(date +%s) - start ))
if [ "${bytes:-0}" -gt 65536 ]; then
  printf "  \033[32m✓\033[0m %-58s %s MB in %ss\n" "verbose tool output drains" "$((bytes / 1048576))" "$elapsed"
  pass=$((pass + 1))
else
  printf "  \033[33m!\033[0m %-58s only %s bytes\n" "verbose tool output drains" "${bytes:-0}"
fi

# Anything Apple has removed that we might still reference.
for gone in /usr/sbin/periodic /etc/periodic; do
  if [ -e "$gone" ]; then
    printf "  \033[32m✓\033[0m %-58s present\n" "$gone"
  else
    printf "  \033[33m!\033[0m %-58s absent on this macOS (must not be relied on)\n" "$gone"
  fi
done

echo ""
if [ "$fail" -eq 0 ]; then
  printf "\033[32m%d checks passed, 0 failed.\033[0m\n\n" "$pass"
  exit 0
else
  printf "\033[31m%d checks passed, %d FAILED — a feature is broken on this macOS version.\033[0m\n\n" "$pass" "$fail"
  exit 1
fi
