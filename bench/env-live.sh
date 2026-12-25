# Source me before any bench/nom call so every invocation binds the same
# oracle configuration -- routes pin their provider binding at init.
set -a
[ -f "$(dirname "${BASH_SOURCE[0]}")/../.env" ] && . "$(dirname "${BASH_SOURCE[0]}")/../.env"
export NOM_ENDPOINT="${NOM_ENDPOINT:-https://api.deepseek.com/v1/chat/completions}"
export NOM_INPUT_MICROS_PER_MILLION="${NOM_INPUT_MICROS_PER_MILLION:-1000000}"
export NOM_CACHE_READ_MICROS_PER_MILLION="${NOM_CACHE_READ_MICROS_PER_MILLION:-100000}"
export NOM_CACHE_WRITE_MICROS_PER_MILLION="${NOM_CACHE_WRITE_MICROS_PER_MILLION:-0}"
export NOM_OUTPUT_MICROS_PER_MILLION="${NOM_OUTPUT_MICROS_PER_MILLION:-2000000}"
export NOM_FIXED_MICROS_PER_REQUEST="${NOM_FIXED_MICROS_PER_REQUEST:-0}"
: "${NOM_API_KEY:=$DEEPSEEK_API_KEY}"
export NOM_API_KEY
export NOM_POLICY=autonomous
export NOM_SESSION_BUDGET_MICROS="${NOM_SESSION_BUDGET_MICROS:-200000}"
set +a
