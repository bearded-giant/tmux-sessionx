#!/usr/bin/env bash

# Common functions used across sessionx scripts

# Get tmux option or fallback to default
tmux_option_or_fallback() {
	local option="$1"
	local fallback="$2"
	local value
	value=$(tmux show-option -gqv "$option")
	if [[ -z "$value" ]]; then
		echo "$fallback"
	else
		echo "$value"
	fi
}

# Validate session name to prevent command injection
validate_session_name() {
	local name="$1"
	# Allow alphanumeric, dash, underscore, dot, and spaces
	# Disallow only dangerous characters like $, `, ;, |, &, etc.
	if [[ "$name" =~ ^[a-zA-Z0-9._[:space:]-]+$ ]]; then
		return 0
	fi
	return 1
}

# Validate path to prevent directory traversal
validate_path() {
	local path="$1"
	# Reject paths with .. or starting with -
	if [[ "$path" == *".."* ]] || [[ "$path" == -* ]]; then
		return 1
	fi
	# Check if path exists and is a directory
	if [[ -d "$path" ]]; then
		return 0
	fi
	return 1
}

# Check if a tmuxinator template exists
is_known_tmuxinator_template() {
	local template="$1"
	if ! command -v tmuxinator &>/dev/null; then
		return 1
	fi
	tmuxinator list --newline 2>/dev/null | grep -q "^${template}$"
}

# Get the tmux plugin manager path
get_tmux_plugin_manager_path() {
	local path="${TMUX_PLUGIN_MANAGER_PATH:-$HOME/.config/tmux/plugins}"
	echo "${path%/}"
}

short_key() {
	local key="$1"
	key="${key//ctrl-/C-}"
	key="${key//alt-/M-}"
	key="${key/btab/S-tab}"
	echo "$key"
}

claude_screen_state() {
	# ponytail: greps Claude Code's TUI strings; breaks when its wording changes
	local tail
	# visible screen only: scrollback keeps dead spinners and prompts from earlier claudes
	tail=$(tmux capture-pane -p -t "$1" 2>/dev/null) || return 0
	# dialog footer sits at the bottom; higher up it is transcript text
	if grep -q -E '^[[:space:]]*❯ [0-9]+\. ' <<< "$tail" || grep -v '^[[:space:]]*$' <<< "$tail" | tail -n 8 | grep -qi 'esc to cancel'; then
		echo "ask"
	# spinner verbs carry accents, hyphens, apostrophes (Sautéing…, Beboppin'…); ⏺ and ❯ lines are transcript
	elif grep -q -E -e '^[^[:space:]⏺❯]+ [^[:space:]][^…]*… \(' <<< "$tail"; then
		echo "busy"
	elif grep -q -e '^❯' -e '⏵⏵' <<< "$tail"; then
		echo "ready"
	fi
}

format_age() {
	local minutes=$(($1 / 60))
	if ((minutes < 60)); then
		echo "${minutes}m"
	else
		printf '%dh%02dm\n' $((minutes / 60)) $((minutes % 60))
	fi
}

claude_panes() {
	local now session pane where dead cmd state at path attention provider model wait scraped
	now=$(date +%s)
	tmux list-panes "$@" -F '#{session_name}|#{pane_id}|#{window_index}.#{pane_index}|#{pane_dead}|#{pane_current_command}|#{@claude_state}|#{@claude_state_at}|#{pane_current_path}|#{?#{&&:#{@claude_attention},#{!=:#{@claude_attention},#{@claude_attention_ack}}},1,}|#{@claude_provider}|#{@claude_model}|#{@claude_wait}' |
		while IFS='|' read -r session pane where dead cmd state at path attention provider model wait; do
			[[ "$dead" == "0" && "$cmd" =~ ^[0-9]+\.[0-9]+\.[0-9]+$|^claude$|^node$|^agy$|^codex$ ]] || continue
			case "$cmd" in
				agy|codex) provider="$cmd" ;;
				*) provider="${provider:-claude}" ;;
			esac
			# a babysit loop idles at its prompt while a sign-off waits on you; claude-ack.sh acks it once seen
			if [[ -n "$attention" ]]; then
				state="ask"
			elif [[ "$provider" == "agy" || "$provider" == "codex" ]]; then
				[[ -z "$state" && "$cmd" == "$provider" ]] && state="ready"
			# esc on a prompt or mid-turn fires no hook, so a hook ask/busy can be stale;
			# a Stop hook that blocks still lets the ready hook fire, so ready can be stale too
			else
				scraped=$(claude_screen_state "$pane")
				if [[ -n "$scraped" && "$scraped" != "$state" && ("$state" != "ready" || "$scraped" == "busy") ]]; then
					state="$scraped"
					at=""
				fi
			fi
			[[ -n "$state" ]] || continue
			[[ "$state" == "ready" && -n "$wait" ]] && state="wait"
			if [[ "$state" == "busy" || ! "$at" =~ ^[0-9]+$ ]]; then
				at=""
			else
				at=$(format_age $((now - at)))
			fi
			printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$session" "$where" "$state" "$at" "$path" "$pane" "$provider" "$model"
		done
}

claude_status_map() {
	local session state age provider p seg esc=$'\033'
	declare -A total=() ptotal=() count=() psingle=() color=([ask]=31 [ready]=32 [wait]=34 [busy]=33) pcolor=([claude]="38;5;208" [agy]="38;5;75" [codex]="38;5;231")
	while IFS='|' read -r session _ state age _ _ provider _; do
		[[ -z "$provider" ]] && provider="claude"
		total["$session"]=$((${total["$session"]:-0} + 1))
		ptotal["$session|$provider"]=$((${ptotal["$session|$provider"]:-0} + 1))
		count["$session|$provider|$state"]=$((${count["$session|$provider|$state"]:-0} + 1))
		psingle["$session|$provider"]="${esc}[${color[$state]:-0}m$state${age:+ $age}${esc}[0m"
	done < <(claude_panes -a)
	for session in "${!total[@]}"; do
		CLAUDE_STATUS["$session"]=""
		for p in claude agy codex; do
			[[ -n "${ptotal["$session|$p"]:-}" ]] || continue
			seg="${esc}[${pcolor[$p]:-0}m$p${esc}[0m "
			# string compare: (( )) would re-evaluate the session name as arithmetic
			if [[ "${ptotal["$session|$p"]}" == "1" ]]; then
				seg+="${psingle["$session|$p"]}"
			else
				local states=""
				for state in ask ready wait busy; do
					if [[ -n "${count["$session|$p|$state"]:-}" ]]; then
						states+="${states:+ · }${esc}[${color[$state]:-0}m$state ${count["$session|$p|$state"]}${esc}[0m"
					fi
				done
				seg+="$states"
			fi
			CLAUDE_STATUS["$session"]+="${CLAUDE_STATUS["$session"]:+ · }$seg"
		done
	done
}

render_session_list() {
	local current="$1" filter_current="$2" sort_order="$3" name_width="$4" pin_color="$5" pinned_only="${6:-false}" claude_status="${7:-on}"
	local session_data timestamp pinned windows alerts name label formatted_time output row row_color reset=$'\033[0m'
	declare -A CLAUDE_STATUS=()
	if [[ "$claude_status" == "on" ]]; then
		claude_status_map
	fi
	session_data=$(tmux list-sessions -F '#{session_last_attached}|#{@sessionx-pinned}|#{session_windows}|#{session_alerts}|#{session_name}|#{@sessionx-label}' | sort $sort_order -t'|' -k1,1)

	while IFS='|' read -r _ _ _ _ name _; do
		[[ -z "$name" ]] && continue
		if (( ${#name} > name_width )); then
			name_width=${#name}
		fi
	done <<< "$session_data"

	output=$(while IFS='|' read -r timestamp pinned windows alerts name label; do
		[[ -z "$name" ]] && continue
		[[ "$filter_current" == "true" && "$name" == "$current" ]] && continue
		[[ "$pinned_only" == "true" && -z "$pinned" ]] && continue
		if [[ "$timestamp" =~ ^[0-9]+$ ]]; then
			formatted_time=$(date -r "$timestamp" "+%b %d %H:%M" 2>/dev/null || echo "Unknown")
		else
			formatted_time="Unknown"
		fi
		row=$(printf "%-${name_width}s | %s | %sw" "$name" "$formatted_time" "$windows")
		if [[ -n "$alerts" ]]; then
			row+="!"
		fi
		if [[ -n "${CLAUDE_STATUS[$name]:-}" ]]; then
			row+=" | ${CLAUDE_STATUS[$name]}"
		fi
		if [[ -n "$label" ]]; then
			row+=" | $label"
		fi
		row_color=""
		if [[ -n "${CLAUDE_STATUS[$name]:-}" ]]; then
			# claude rows are already marked, so a pin adds no color there
			row_color="36"
		elif [[ -n "$pinned" ]]; then
			row_color="$pin_color"
		fi
		if [[ -n "$row_color" ]]; then
			# status colors end in a reset, which would drop the row color for the rest of the row
			printf "\033[%sm%s\033[0m\n" "$row_color" "${row//"$reset"/"$reset"$'\033['"$row_color"m}"
		else
			printf "%s\n" "$row"
		fi
	done <<< "$session_data")

	if [[ -z "$output" ]]; then
		echo "$current"
	else
		echo "$output"
	fi
}

SESSIONX_STATE_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/sessionx/sessions"
SESSIONX_SPLIT_FILE="${SESSIONX_STATE_FILE%/*}/list-pane-width"

save_session_meta() {
	local name="$1" pinned label tmp
	pinned=$(tmux show-option -t "$name" -qv @sessionx-pinned 2>/dev/null || true)
	label=$(tmux show-option -t "$name" -qv @sessionx-label 2>/dev/null || true)
	mkdir -p "$(dirname "$SESSIONX_STATE_FILE")"
	touch "$SESSIONX_STATE_FILE"
	tmp=$(mktemp)
	awk -F'|' -v n="$name" '$1 != n' "$SESSIONX_STATE_FILE" > "$tmp"
	if [[ -n "$pinned$label" ]]; then
		printf '%s|%s|%s\n' "$name" "$pinned" "$label" >> "$tmp"
	fi
	mv "$tmp" "$SESSIONX_STATE_FILE"
}

forget_session_meta() {
	local name="$1" tmp
	[[ -f "$SESSIONX_STATE_FILE" ]] || return 0
	tmp=$(mktemp)
	awk -F'|' -v n="$name" '$1 != n' "$SESSIONX_STATE_FILE" > "$tmp"
	mv "$tmp" "$SESSIONX_STATE_FILE"
}

restore_session_meta() {
	[[ -f "$SESSIONX_STATE_FILE" ]] || return 0
	local name pinned label live_name live_pinned live_label
	declare -A seen live_pinned_by live_label_by
	while IFS='|' read -r live_name live_pinned live_label; do
		[[ -z "$live_name" ]] && continue
		seen[$live_name]=1
		live_pinned_by[$live_name]="$live_pinned"
		live_label_by[$live_name]="$live_label"
	done < <(tmux list-sessions -F '#{session_name}|#{@sessionx-pinned}|#{@sessionx-label}')
	while IFS='|' read -r name pinned label; do
		[[ -z "$name" || -z "${seen[$name]:-}" ]] && continue
		if [[ -n "$pinned" && -z "${live_pinned_by[$name]:-}" ]]; then
			tmux set-option -t "$name" @sessionx-pinned 1
		fi
		if [[ -n "$label" && -z "${live_label_by[$name]:-}" ]]; then
			tmux set-option -t "$name" @sessionx-label "$label"
		fi
	done < "$SESSIONX_STATE_FILE"
}
