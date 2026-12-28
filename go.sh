A=./BenchA.app/Contents/MacOS/BenchA; B=./BenchB.app/Contents/MacOS/BenchB; X=./BenchX.app/Contents/MacOS/BenchX
go(){ # label sender receiver fps thread [recvbusy] [sendbusy]
  N=b$RANDOM; FPS=$4 THREAD=$5 BUSY=${7:-0} $2 serve $N 6 > s.$N 2>&1 & SP=$!; sleep 1.8; BUSY=${6:-0} $3 receive $N 3.5 > r.$N 2>&1; wait $SP
  printf "%-26s | %s | %s\n" "$1" "$(grep SEND s.$N | sed 's/SEND //')" "$(grep RECV r.$N | sed 's/RECV //')"; grep -h "FAILED" s.$N r.$N; rm -f s.$N r.$N; }
