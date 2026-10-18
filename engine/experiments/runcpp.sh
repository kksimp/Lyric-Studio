#!/bin/zsh
# usage: runcpp.sh <tag> [limit_gb] [extra ace-synth args...]   (ace-synth on outputs/<tag>/request.json, under the memory guard)
cd "$(dirname "$0")/.."
/usr/bin/time -l python3 guard.py --limit-gb ${2:-7} --log outputs/$1/mem.log -- \
  acestep.cpp/build/ace-synth --models models/gguf --request outputs/$1/request.json ${@:3} > outputs/$1/run.log 2>&1
echo "EXIT $?" >> outputs/$1/run.log
