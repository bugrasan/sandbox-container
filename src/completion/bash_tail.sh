_sbxctr_candidates() {
  _sbxctr_kind=none
  _sbxctr_reply=()
  (( ${#_sbxctr_words[@]} >= 2 )) || return 0
  _sbxctr_pick "${_sbxctr_words[@]:1}"
  _sbxctr_kind=$_sbxctr_K
  IFS=' ' read -ra _sbxctr_reply <<<"$_sbxctr_R"
  return 0
}
_sbxctr() {
  local -a _sbxctr_words _sbxctr_reply
  local _sbxctr_kind cur IFS=$'\n'
  _sbxctr_line_words
  _sbxctr_candidates
  cur=${_sbxctr_words[${#_sbxctr_words[@]}-1]}
  COMPREPLY=()
  case $_sbxctr_kind in
    words) COMPREPLY=( $(compgen -W "${_sbxctr_reply[*]}" -- "$cur") ) ;;
    dirs)
      COMPREPLY=( $(compgen -d -- "$cur") )
      compopt -o filenames 2>/dev/null ;;
  esac
  return 0
}
