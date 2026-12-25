log()  { printf "\n\033[1;34m[STEP]\033[0m %s\n" "$*"; }
pass() { printf "\033[1;32m  [OK]\033[0m %s\n" "$*"; }
fail() { printf "\033[1;31m[FAIL]\033[0m %s\n" "$*" >&2; exit 1; }

# Check 6: Streamlit health endpoint

if curl -fsS http://127.0.0.1:8501 >/dev/null 2>&1; then
  pass "Streamlit UI healthy on http://localhost:8501"
elif curl -fsS http://127.0.0.1:8502 >/dev/null 2>&1; then
  pass "Streamlit UI healthy on http://localhost:8502"
else
  fail "Streamlit health endpoint unreachable on ports 8501 and 8502"
fi
