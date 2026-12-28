_sbxctr_candidates() {
  REPLY=none
  reply=()
  (( CURRENT >= 2 )) || return 0
  _sbxctr_pick "${(@)words[2,CURRENT]}"
  REPLY=$_sbxctr_K
  reply=( ${=_sbxctr_R} )
  return 0
}
_sbxctr() {
  local REPLY
  local -a reply
  _sbxctr_candidates
  case $REPLY in
    words) compadd -a reply ;;
    dirs) _path_files -/ ;;
  esac
}
