# Four programs side by side, each reading `$2` pages at once, for `$3` seconds.
prog=$1; at=$2; end=$((SECONDS + $3)); lanes=${4:-4}
lane() {
  local runs=0 bad="" code
  while (( SECONDS < end )); do
    code=0; perl -e 'alarm 400; exec @ARGV' $prog $at 60 > /dev/null 2>&1 || code=$?
    runs=$((runs + 1)); if (( code )); then bad="$bad $code"; echo "lane $1, run $runs: exit $code at $SECONDS s"; fi
  done
  echo "TOTAL lane $1, $at at once: $((runs * 60)) pages in $runs runs, ended badly:${bad:- none}"
}
for n in $(seq 1 $lanes); do lane $n & done; wait
