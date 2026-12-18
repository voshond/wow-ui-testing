#!/bin/sh
# Stands in for ssh in the --remote specs (WOWTEST_SSH): runs the command on
# this machine, in $WUT_FAKE_HOME as the host's home folder. The host "down"
# refuses the connection; WUT_FAKE_FAIL=1 makes every spec worker fail as a
# dropped connection does (status 255). Each login (a new shared connection)
# adds a line to $WUT_FAKE_HOME/logins.
while [ $# -gt 0 ]; do
	case "$1" in
		-o)
			[ "$2" = ControlMaster=yes ] && echo login >> "$WUT_FAKE_HOME/logins"
			shift 2 ;;
		-S) shift 2 ;;
		-O) exit 0 ;;
		-n) exec </dev/null; shift ;;
		-*) shift ;;
		*) break ;;
	esac
done
host="$1"
shift
if [ "$host" = down ]; then
	echo "ssh: connect to host down port 22: Connection refused" >&2
	exit 255
fi
case "$*" in
	*--child*) if [ -n "$WUT_FAKE_FAIL" ]; then exit 255; fi ;;
esac
cd "$WUT_FAKE_HOME" && exec sh -c "$*"
