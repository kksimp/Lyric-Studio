#!/bin/zsh
# usage: run.sh <seconds> <tag> [limit_gb]   (runs experiments/gen.py under the memory guard)
cd "$(dirname "$0")/.."
PYTHONFAULTHANDLER=1 PYTORCH_ENABLE_MPS_FALLBACK=1 /usr/bin/time -l python3 guard.py --limit-gb ${3:-7} --log outputs/$2.mem -- \
  ACE-Step-1.5/.venv/bin/python experiments/gen.py $1 $2 > outputs/$2.log 2>&1
echo "EXIT $?" >> outputs/$2.log
