# Run from raid/ after building: sh tests/run.sh [step...]
here=$(pwd)
. "$here/tests/lib.sh"
for step in ${*:-"$here"/tests/step*.sh}; do
	case $step in /*) ;; *) step=$here/tests/$step.sh ;; esac
	echo "--- $(basename "$step" .sh)"
	. "$step"
done
echo "$CHECKS checks, $FAILURES failures"
[ $FAILURES -eq 0 ]
