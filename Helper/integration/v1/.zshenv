typeset -g __virgy_boot=$ZDOTDIR
if [[ -n $VIRGY_ZDOTDIR ]]; then ZDOTDIR=$VIRGY_ZDOTDIR; else unset ZDOTDIR; fi
unset VIRGY_ZDOTDIR
[[ -r ${ZDOTDIR:-$HOME}/.zshenv ]] && source "${ZDOTDIR:-$HOME}/.zshenv"
typeset -g __virgy_user=${ZDOTDIR-}
ZDOTDIR=$__virgy_boot
