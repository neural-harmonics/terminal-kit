if [[ ${HISTFILE-} == "$ZDOTDIR/.zsh_history" ]]; then HISTFILE=${__virgy_user:-$HOME}/.zsh_history; fi
if [[ -n $__virgy_user ]]; then ZDOTDIR=$__virgy_user; else unset ZDOTDIR; fi
unset __virgy_boot __virgy_user
[[ -r ${ZDOTDIR:-$HOME}/.zshrc ]] && source "${ZDOTDIR:-$HOME}/.zshrc"
autoload -Uz add-zsh-hook add-zle-hook-widget

# The theme may rebuild either prompt at any time. Only ZLE knows when
# an empty primary editor is accepting a new command. Never send its buffer.
__virgy_editor() {
    emulate -L zsh
    local state=editing
    if [[ $CONTEXT == start && -z $PREBUFFER && -z $BUFFER && $LASTWIDGET != zle-isearch-update &&
          ( $KEYMAP == main || $KEYMAP == emacs || $KEYMAP == viins ) ]] &&
       (( ! PENDING && ! KEYS_QUEUED_COUNT && ! ISEARCHMATCH_ACTIVE )); then
        state=ready
    fi
    if [[ $state == ready || ${__virgy_state-} != $state ]]; then
        builtin printf '\033]133;V;%s\007' "$state"
    fi
    typeset -g __virgy_state=$state
}
# The search editor can have an empty BUFFER and no match. Its update
# widget identifies search redraws even when Ctrl-C skips isearch-exit.
__virgy_isearch() {
    if [[ ${__virgy_state-} != editing ]]; then
        builtin printf '\033]133;V;editing\007'
        typeset -g __virgy_state=editing
    fi
}
__virgy_finish() {
    unset __virgy_state
    builtin printf '\033]133;V;finish\007'
}
__virgy_preexec() {
    emulate -L zsh
    typeset -g __virgy_running=1
    # Use the submitted history entry, independent of prompt position and
    # transient redraws. Keep control characters out of the OSC payload.
    local entry=${1[1,8192]}
    builtin printf '\033]133;V;C;%s\007' "${entry//[[:cntrl:]]/ }"
}
__virgy_precmd() {
    local result=$?
    if [[ -n ${__virgy_running-} ]]; then builtin printf '\033]133;V;D;%d\007' "$result"; fi
    unset __virgy_running
    builtin printf '\033]7;file://localhost%s\007\033]133;V;A\007' "${PWD//\%/%25}"
    return 0
}
add-zsh-hook preexec __virgy_preexec
add-zsh-hook precmd __virgy_precmd
add-zle-hook-widget line-init __virgy_editor
add-zle-hook-widget line-pre-redraw __virgy_editor
add-zle-hook-widget line-finish __virgy_finish
add-zle-hook-widget isearch-update __virgy_isearch
