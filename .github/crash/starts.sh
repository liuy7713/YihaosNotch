# Starts the reading program again and again in each way, and counts how each ends.
prog=$1; end=$((SECONDS + $2)); cycles=0
typeset -A bad; typeset -A took
while (( SECONDS < end )); do
  cycles=$((cycles + 1))
  for way in "8 12" "2 6" "app 0" "1 4"; do
    began=$SECONDS; code=0
    perl -e 'alarm 120; exec @ARGV' $prog ${=way} > /dev/null 2>&1 || code=$?
    took[$way]=$(( ${took[$way]:-0} + SECONDS - began ))
    if (( code )); then bad[$way]="${bad[$way]:-} $code"; echo "cycle $cycles, $way: exit $code"; fi
  done
done
for way in "8 12" "2 6" "app 0" "1 4"; do echo "TOTAL $way: $cycles starts, ended badly:${bad[$way]:- none}, $((${took[$way]} / cycles)) s each"; done
