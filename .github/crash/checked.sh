# Reads with macOS's memory checks on, so that using freed memory crashes instead of passing by.
prog=$1; end=$((SECONDS + $2)); cycles=0
typeset -A bad; typeset -A runs
go() { # name, then the program's arguments
  local name=$1 code=0; shift
  $prog $@ > out.txt 2>&1 & local p=$!; ( sleep 240; kill -9 $p 2> /dev/null ) & local w=$!
  wait $p || code=$?; kill $w 2> /dev/null
  runs[$name]=$(( ${runs[$name]:-0} + 1 ))
  if (( code )); then bad[$name]="${bad[$name]:-} $code"; echo "$name: exit $code at $SECONDS s"; fi
}
while (( SECONDS < end )); do
  cycles=$((cycles + 1))
  for way in "8 24" "2 12" "app 0" "1 8"; do
    ( true ); export MallocScribble=1 MallocPreScribble=1; go "scribble $way" ${=way}; unset MallocScribble MallocPreScribble
    export DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib
    if [[ $prog != /* ]]; then prog=$PWD/$prog; fi
    go "guard $way" ${=way}; unset DYLD_INSERT_LIBRARIES
  done
done
for name in ${(ok)runs}; do echo "TOTAL $name: ${runs[$name]} runs, ended badly:${bad[$name]:- none}"; done
tail -2 out.txt
