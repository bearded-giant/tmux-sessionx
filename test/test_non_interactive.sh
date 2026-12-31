#!/usr/bin/env bash
set -euo pipefail

# Non-interactive tests for tmux-sessionx

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Test directory setup
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$TEST_DIR")"
SCRIPT_DIR="$PROJECT_DIR/scripts"

echo "==========================================="
echo "SessionX Non-Interactive Test Suite"
echo "==========================================="
echo

# Test counters
TESTS_PASSED=0
TESTS_FAILED=0

# Helper function
test_function() {
    local test_name="$1"
    local test_cmd="$2"
    
    echo -n "Testing $test_name... "
    if eval "$test_cmd" >/dev/null 2>&1; then
        echo -e "${GREEN}PASSED${NC}"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        echo -e "${RED}FAILED${NC}"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# 1. Test common.sh functions
echo -e "${BLUE}1. Testing common.sh functions${NC}"
echo "------------------------------"

test_function "validate_session_name (valid)" "
    source '$SCRIPT_DIR/common.sh'
    validate_session_name 'my-session_123'
"

test_function "validate_session_name (invalid)" "
    source '$SCRIPT_DIR/common.sh'
    ! validate_session_name 'bad;name$(id)'
"

test_function "validate_path (valid)" "
    source '$SCRIPT_DIR/common.sh'
    validate_path '$HOME'
"

test_function "validate_path (invalid ../)" "
    source '$SCRIPT_DIR/common.sh'
    ! validate_path '../../../etc/passwd'
"

# 2. Test tmuxinator.sh functions
echo -e "\n${BLUE}2. Testing tmuxinator.sh functions${NC}"
echo "---------------------------------"

test_function "is_tmuxinator_enabled function exists" "
    source '$SCRIPT_DIR/common.sh'
    source '$SCRIPT_DIR/tmuxinator.sh'
    type -t is_tmuxinator_enabled >/dev/null
"

# 3. Test sessionx.sh loading
echo -e "\n${BLUE}3. Testing sessionx.sh loading${NC}"
echo "-----------------------------"

test_function "sessionx.sh sources without error" "
    (
        # Mock functions that would require tmux
        tmux() { return 0; }
        export -f tmux
        
        # Source in subshell to avoid polluting environment
        source '$SCRIPT_DIR/sessionx.sh' 2>/dev/null || true
        
        # Check if key functions are defined
        type -t load_tmux_options >/dev/null
    )
"

# 4. Test option parsing
echo -e "\n${BLUE}4. Testing option parsing${NC}"
echo "------------------------"

test_function "tmux option parsing regex" "
    line='@sessionx-bind o'
    [[ \"\$line\" =~ ^(@[^[:space:]]+)[[:space:]](.*)$ ]]
    [[ \"\${BASH_REMATCH[1]}\" == '@sessionx-bind' ]]
    [[ \"\${BASH_REMATCH[2]}\" == 'o' ]]
"

test_function "preview scroll option parsing" "
    line='@sessionx-enable-preview-scroll true'
    [[ \"\$line\" =~ ^(@[^[:space:]]+)[[:space:]](.*)$ ]]
    [[ \"\${BASH_REMATCH[1]}\" == '@sessionx-enable-preview-scroll' ]]
    [[ \"\${BASH_REMATCH[2]}\" == 'true' ]]
"

# 5. Test help script
echo -e "\n${BLUE}5. Testing help.sh${NC}"
echo "-----------------"

test_function "help.sh executes" "
    bash '$SCRIPT_DIR/help.sh' | grep -q 'Keybindings'
"

# 6. Test error conditions
echo -e "\n${BLUE}6. Testing error conditions${NC}"
echo "--------------------------"

test_function "sessionx.sh fails outside tmux" "
    (
        unset TMUX
        ! bash '$SCRIPT_DIR/sessionx.sh' 2>/dev/null
    )
"

# 7. Test helper scripts
echo -e "\n${BLUE}7. Testing helper scripts${NC}"
echo "------------------------"

test_function "kill-session.sh exists and is executable" "
    [[ -f '$SCRIPT_DIR/kill-session.sh' ]] && [[ -x '$SCRIPT_DIR/kill-session.sh' ]]
"

test_function "reload-sessions.sh exists and is executable" "
    [[ -f '$SCRIPT_DIR/reload-sessions.sh' ]] && [[ -x '$SCRIPT_DIR/reload-sessions.sh' ]]
"

test_function "kill-session.sh handles input correctly" "
    (
        # Create a test session
        tmux new-session -d -s test-kill-$$
        # Run kill script
        bash '$SCRIPT_DIR/kill-session.sh' 'test-kill-$$                         | Dec 22 17:00' 'off' '/tmp/test-kill.log'
        # Verify session was killed
        ! tmux has-session -t test-kill-$$ 2>/dev/null
    )
"

# 8. Test claude status column
echo -e "\n${BLUE}8. Testing claude status column${NC}"
echo "------------------------"

# a copied binary, not a symlink: tmux reports the real binary name for symlinks
FAKE_BIN=$(mktemp -d)
cp "$(command -v bash)" "$FAKE_BIN/claude"
# trailing ':' stops bash from exec-ing sleep, which would rename the pane command
FAKE_CLAUDE="$FAKE_BIN/claude -c 'sleep 60; :'"
CLAUDE_A="sx-claude-a-$$"
CLAUDE_B="sx-claude-b-$$"
tmux new-session -d -s "$CLAUDE_A" "$FAKE_CLAUDE"
tmux set-option -p -t "$CLAUDE_A" @claude_state ask
tmux set-option -p -t "$CLAUDE_A" @claude_state_at $(($(date +%s) - 600))
tmux new-session -d -s "$CLAUDE_B" "$FAKE_BIN/claude -c 'printf \"❯ \\n\"; sleep 60; :'"
tmux set-option -p -t "$CLAUDE_B" @claude_state busy
CLAUDE_C="sx-claude-c-$$"
# a finished claude leaves its spinner in scrollback; seq pushes it off screen
tmux new-session -d -s "$CLAUDE_C" "$FAKE_BIN/claude -c 'printf \"✳ Germinating… (0s)\\n\"; seq 30; printf \"❯ \\n\"; sleep 60; :'"
sleep 0.5

plain() { sed $'s/\033\\[[0-9;]*m//g'; }

test_function "lone claude pane shows hook state and idle age" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_A ' | grep -q '| claude ask 10m\$'
"

test_function "stale hook busy is corrected by the screen" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_B ' | grep -q '| claude ready\$'
"

test_function "spinner in scrollback does not count as busy" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_C ' | grep -q '| claude ready\$'
"

tmux respawn-pane -k -t "$CLAUDE_B" "$FAKE_BIN/claude -c 'printf \"❯ old prompt\n  pick one\n  enter to select · esc to cancel\n\"; sleep 60; :'"
sleep 0.5
test_function "lowercase dialog footer counts as ask" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_B ' | grep -q '| claude ask'
"

tmux set-option -p -t "$CLAUDE_C" @claude_attention "MR !1: 1 thread(s) need your sign-off"
test_function "babysit attention shows as ask over a ready screen" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_C ' | grep -q '| claude ask\$'
"

tmux set-option -p -t "$CLAUDE_C" @claude_attention $'MR !1 ready | held\nhttps://example.com'
test_function "two-line attention still shows as ask" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_C ' | grep -q '| claude ask\$'
"
tmux set-option -p -t "$CLAUDE_C" -F @claude_attention_ack '#{@claude_attention}'
test_function "acked attention drops back to the pane's state" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_C ' | grep -q '| claude ready\$'
"

PANE_READY=$(tmux split-window -d -P -F '#{pane_id}' -t "$CLAUDE_A" "$FAKE_CLAUDE")
tmux set-option -p -t "$PANE_READY" @claude_state ready

test_function "several claude panes show counts per state" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_A ' | grep -q '| claude ask 1 · ready 1\$'
"

tmux set-option -p -t "$PANE_READY" @claude_wait 1
test_function "ready pane with a pending wakeup shows as wait" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_A ' | grep -q '| claude ask 1 · wait 1\$'
"
tmux set-option -p -t "$PANE_READY" -u @claude_wait

test_function "claude states are colored ask red, ready green" "
    out=\$(bash '$SCRIPT_DIR/reload-sessions.sh' x | grep -F '$CLAUDE_A ')
    [[ \"\$out\" == *\$'\\033[38;5;208mclaude\\033[0m'*\$'\\033[31mask 1\\033[0m'*\$'\\033[32mready 1\\033[0m'* ]]
"

test_function "claude row is cyan and keeps cyan after claude status" "
    tmux set-option -t '$CLAUDE_A' @sessionx-label lbl
    out=\$(bash '$SCRIPT_DIR/reload-sessions.sh' x | grep -F '$CLAUDE_A ')
    tmux set-option -u -t '$CLAUDE_A' @sessionx-label
    [[ \"\$out\" == \$'\\033[36m$CLAUDE_A '* && \"\$out\" == *\$'ready 1\\033[0m\\033[36m | lbl\\033[0m' ]]
"

test_function "pinned claude row stays cyan, not pin color" "
    tmux set-option -t '$CLAUDE_A' @sessionx-pinned 1
    out=\$(bash '$SCRIPT_DIR/reload-sessions.sh' x | grep -F '$CLAUDE_A ')
    tmux set-option -u -t '$CLAUDE_A' @sessionx-pinned
    [[ \"\$out\" == \$'\\033[36m'* && \"\$out\" != *'1;33m'* ]]
"

cp "$(command -v bash)" "$FAKE_BIN/agy"
AGY_S="sx-agy-$$"
tmux new-session -d -s "$AGY_S" "$FAKE_BIN/agy -c 'printf \"❯ \\n\"; sleep 60; :'"
tmux set-option -p -t "$AGY_S" @claude_provider agy
tmux set-option -p -t "$AGY_S" @claude_model neon
tmux set-option -p -t "$AGY_S" @claude_state busy
sleep 0.3

test_function "agy pane denotes agy in blue and skips claude screen scraping" "
    out=\$(bash '$SCRIPT_DIR/reload-sessions.sh' x | grep -F '$AGY_S ')
    [[ \"\$out\" == *\$'\\033[38;5;75magy\\033[0m'* ]] && echo \"\$out\" | plain | grep -q '| agy busy\$'
"

PANE_MIX=$(tmux split-window -d -P -F '#{pane_id}' -t "$AGY_S" "$FAKE_CLAUDE")
tmux set-option -p -t "$PANE_MIX" @claude_state ready
sleep 0.2

test_function "mixed claude and agy session denotes both providers" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$AGY_S ' | grep -q '| claude ready · agy busy\$'
"

cp "$(command -v bash)" "$FAKE_BIN/codex"
CODEX_PANE=$(tmux split-window -d -P -F '#{pane_id}' -t "$AGY_S" "$FAKE_BIN/codex -c 'printf \"❯ \\n\"; sleep 60; :'")
tmux set-option -p -t "$CODEX_PANE" @claude_model gpt-6
tmux set-option -p -t "$CODEX_PANE" @claude_state busy
sleep 0.3

test_function "codex is white in mixed sessions and keeps its hook state" "
    out=\$(bash '$SCRIPT_DIR/reload-sessions.sh' x | grep -F '$AGY_S ')
    [[ \"\$out\" == *\$'\\033[38;5;231mcodex\\033[0m'* ]] && echo \"\$out\" | plain | grep -q '| claude ready · agy busy · codex busy\$'
"

test_function "codex preview shows the model in white" "
    out=\$(bash '$SCRIPT_DIR/preview.sh' '$AGY_S')
    [[ \"\$out\" == *\$'\\033[1;38;5;231mcodex:gpt-6\\033[0m'* ]]
"

tmux kill-session -t "$AGY_S"

PLAIN_S="sx-plain-$$"
tmux new-session -d -s "$PLAIN_S" "sleep 60"

test_function "session without claude is not cyan" "
    ! bash '$SCRIPT_DIR/reload-sessions.sh' x | grep -F '$PLAIN_S ' | grep -qF \$'\\033[36m'
"

test_function "pinned session without claude keeps pin color" "
    tmux set-option -t '$PLAIN_S' @sessionx-pinned 1
    out=\$(bash '$SCRIPT_DIR/reload-sessions.sh' x | grep -F '$PLAIN_S ')
    tmux set-option -u -t '$PLAIN_S' @sessionx-pinned
    [[ \"\$out\" == \$'\\033[1;33m$PLAIN_S '* ]]
"

tmux kill-session -t "$PLAIN_S"

tmux set-option -p -t "$PANE_READY" remain-on-exit on
tmux respawn-pane -k -t "$PANE_READY" "$FAKE_BIN/claude -c ':'"
sleep 0.3

test_function "dead claude pane is skipped" "
    bash '$SCRIPT_DIR/reload-sessions.sh' x | plain | grep '$CLAUDE_A ' | grep -q '| claude ask 10m\$'
"

tmux kill-session -t "$CLAUDE_A"
tmux kill-session -t "$CLAUDE_B"
tmux kill-session -t "$CLAUDE_C"
rm -rf "${FAKE_BIN:?}"

# 9. Test split persistence
echo -e "\n${BLUE}9. Testing split persistence${NC}"
echo "------------------------"

SPLIT_STATE=$(mktemp -d)
split() { XDG_STATE_HOME="$SPLIT_STATE" bash "$SCRIPT_DIR/save-split.sh" "$@"; }

test_function "undragged split is not saved" "
    FZF_COLUMNS=150 FZF_PREVIEW_LEFT=55 split start
    FZF_COLUMNS=150 FZF_PREVIEW_LEFT=55 FZF_PREVIEW_COLUMNS=93 split end 65
    [[ ! -f '$SPLIT_STATE/sessionx/list-pane-width' ]]
"

# preview grew 19 columns from floor(150 * 65%) = 97 to 116, 77% of 150
test_function "dragged split saves the list percent" "
    FZF_COLUMNS=150 FZF_PREVIEW_LEFT=55 split start
    FZF_COLUMNS=150 FZF_PREVIEW_LEFT=36 FZF_PREVIEW_COLUMNS=112 split end 65
    [[ \$(cat '$SPLIT_STATE/sessionx/list-pane-width') == 23 ]]
"

test_function "split is not saved when the popup was resized" "
    rm -f '$SPLIT_STATE/sessionx/list-pane-width'
    FZF_COLUMNS=150 FZF_PREVIEW_LEFT=55 split start
    FZF_COLUMNS=120 FZF_PREVIEW_LEFT=36 FZF_PREVIEW_COLUMNS=80 split end 65
    [[ ! -f '$SPLIT_STATE/sessionx/list-pane-width' ]]
"

rm -r "${SPLIT_STATE:?}"

# Summary
echo
echo "==========================================="
echo -e "${BLUE}Test Summary${NC}"
echo "==========================================="
echo -e "Passed: ${GREEN}$TESTS_PASSED${NC}"
echo -e "Failed: ${RED}$TESTS_FAILED${NC}"

if [[ $TESTS_FAILED -eq 0 ]]; then
    echo -e "\n${GREEN}✓ All non-interactive tests passed!${NC}"
    exit 0
else
    echo -e "\n${RED}✗ Some tests failed${NC}"
    exit 1
fi
