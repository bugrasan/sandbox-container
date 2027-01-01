_sbxctr_opt() {
  local f=$1 x
  shift
  [[ $_sbxctr_used == *" $f "* ]] && return 0
  for x; do [[ $_sbxctr_used == *" $x "* ]] && return 0; done
  _sbxctr_R+=" $f"
  return 0
}
# The names of the credential files
_sbxctr_creds() {
  local f
  if [[ -n ${ZSH_VERSION-} ]]; then setopt localoptions nullglob; fi
  for f in "${XDG_CONFIG_HOME:-$HOME/.config}"/sbxctr/credentials.available/*.toml; do
    [[ -e $f ]] || continue
    f=${f##*/}
    _sbxctr_R+=" ${f%.toml}"
  done
  return 0
}
_sbxctr_pick() {
  local n=$# sub=${1-} prev= f= verb=
  _sbxctr_K=none _sbxctr_R= _sbxctr_used=" "
  prev=$sub
  if (( n == 1 )); then
    _sbxctr_K=words
    _sbxctr_R='init update exec attach keep completion config cf cred credential pm podman install doctor help up ps stop start down proxy-restart dk docker -h --help -v --version'
    return 0
  fi
  shift
  if (( n > 2 )); then verb=$1; fi
  while (( $# > 1 )); do
    case $1 in
      --*=*) _sbxctr_used+="${1%%=*} " ;;
      *) _sbxctr_used+="$1 " ;;
    esac
    prev=$1; shift
  done
  # OUT-04: the value of --console; only the commands that take it offer it
  if [[ $prev == --console ]]; then
    f=$sub
    case $sub in pm|podman|cf|config|cred|credential) f="group $verb" ;; esac
    case $f in
      help|dk|docker|exec|'group '|'group -'*) ;;
      *) _sbxctr_K=words; _sbxctr_R='auto tty plain'; return 0 ;;
    esac
  fi
  case $sub in
    init)
      case $prev in
        --dir|--code-dir) _sbxctr_K=dirs; return 0 ;;
        --name|--repo) return 0 ;;
      esac
      _sbxctr_K=words
      _sbxctr_opt --here --dir --code-dir
      _sbxctr_opt --name
      _sbxctr_opt --dir --here --code-dir
      _sbxctr_opt --code-dir --here --dir
      for f in --repo --no-relative-worktrees --interactive --console --help; do
        _sbxctr_opt $f
      done ;;
    update)
      _sbxctr_K=words
      _sbxctr_opt --dry-run --yes -y; _sbxctr_opt --yes -y --dry-run
      _sbxctr_opt --console; _sbxctr_opt --help ;;
    exec)
      _sbxctr_K=words
      if [[ $prev == --service ]]; then _sbxctr_R='agent proxy'; return 0; fi
      _sbxctr_opt --service; _sbxctr_opt --help ;;
    keep)
      _sbxctr_K=words
      if [[ $prev == --service ]]; then _sbxctr_R='agent proxy'; return 0; fi
      _sbxctr_opt --service; _sbxctr_opt --force; _sbxctr_opt --console; _sbxctr_opt --help ;;
    completion)
      _sbxctr_K=words
      [[ $prev == --aliases ]] && { _sbxctr_K=none; return 0; }
      if [[ $_sbxctr_used != *" bash "* && $_sbxctr_used != *" zsh "* ]]; then
        _sbxctr_R='bash zsh'
        [[ $1 == -* ]] || return 0
      fi
      _sbxctr_opt --aliases
      _sbxctr_opt --write
      if [[ $_sbxctr_used == *" --write "* ]]; then _sbxctr_opt --force; _sbxctr_opt --console; fi
      _sbxctr_opt --help ;;
    install)
      [[ $prev == --install-dir ]] && { _sbxctr_K=dirs; return 0; }
      [[ $prev == --aliases ]] && return 0
      _sbxctr_K=words
      [[ $prev == --completion ]] && { _sbxctr_R='bash zsh'; return 0; }
      _sbxctr_opt --install-dir
      _sbxctr_opt --aliases
      _sbxctr_opt --completion --no-completion
      _sbxctr_opt --no-completion --completion
      _sbxctr_opt --force
      _sbxctr_opt --console
      _sbxctr_opt --help ;;
    up) _sbxctr_K=words; _sbxctr_opt --allow-proxy-restart; _sbxctr_opt --allow-proxy-pull; _sbxctr_opt --console; _sbxctr_opt --help ;;
    doctor|attach) _sbxctr_K=words; _sbxctr_opt --console; _sbxctr_opt --help ;;
    down) _sbxctr_K=words; _sbxctr_opt --now; _sbxctr_opt --console; _sbxctr_opt --help ;;
    proxy-restart) _sbxctr_K=words; _sbxctr_opt --allow-all-hosts; _sbxctr_opt --console; _sbxctr_opt --help ;;
    ps|stop|start)
      _sbxctr_K=words; _sbxctr_opt --console; _sbxctr_opt --help ;;
    pm|podman)
      _sbxctr_K=words
      case $verb in
        up) _sbxctr_opt --allow-proxy-restart; _sbxctr_opt --allow-proxy-pull; _sbxctr_opt --console; _sbxctr_opt --help ;;
        down) _sbxctr_opt --now; _sbxctr_opt --console; _sbxctr_opt --help ;;
        proxy-restart) _sbxctr_opt --allow-all-hosts; _sbxctr_opt --console; _sbxctr_opt --help ;;
        ps|stop|start) _sbxctr_opt --console; _sbxctr_opt --help ;;
        *) if (( n == 2 )); then
             _sbxctr_R='up ps stop start down proxy-restart --help'
           else _sbxctr_K=none; fi ;;
      esac ;;
    cf|config)
      _sbxctr_K=words
      case $verb in
        show|path|validate)
          _sbxctr_opt --user --project; _sbxctr_opt --project --user
          _sbxctr_opt --console
          _sbxctr_opt --help ;;
        gen)
          _sbxctr_opt --user --project; _sbxctr_opt --project --user
          _sbxctr_opt --dry-run --diff --force
          _sbxctr_opt --diff --dry-run --force
          _sbxctr_opt --force --dry-run --diff
          _sbxctr_opt --console
          _sbxctr_opt --help ;;
        keys) _sbxctr_opt --console; _sbxctr_opt --help ;;
        mounts)
          _sbxctr_opt --update --force; _sbxctr_opt --force --update
          _sbxctr_opt --diff; _sbxctr_opt --console; _sbxctr_opt --help ;;
        ca) _sbxctr_opt --replace; _sbxctr_opt --console; _sbxctr_opt --help ;;
        *) if (( n == 2 )); then
             _sbxctr_R='show path gen keys validate mounts ca --help'
           else _sbxctr_K=none; fi ;;
      esac ;;
    cred|credential)
      _sbxctr_K=words
      case $verb in
        list) _sbxctr_opt --check; _sbxctr_opt --console; _sbxctr_opt --help ;;
        install)
          _sbxctr_opt --contrib --all; _sbxctr_opt --all --contrib
          _sbxctr_opt --yes; _sbxctr_opt --console; _sbxctr_opt --help ;;
        enable|disable|remove)
          _sbxctr_creds
          _sbxctr_opt --yes; _sbxctr_opt --console; _sbxctr_opt --help ;;
        cleanup) _sbxctr_opt --force; _sbxctr_opt --console; _sbxctr_opt --help ;;
        set|unset|provision)
          if (( n == 3 )); then _sbxctr_creds; fi
          _sbxctr_opt --console; _sbxctr_opt --help ;;
        *) if (( n == 2 )); then
             _sbxctr_R='list install remove set unset enable disable cleanup provision --help'
           else _sbxctr_K=none; fi ;;
      esac ;;
    help)
      _sbxctr_K=words
      if (( n == 2 )); then
        _sbxctr_R='init update exec attach keep completion install doctor help dk docker config cf cred credential pm podman up ps stop start down proxy-restart'
      elif (( n == 3 )); then
        case $prev in
          config|cf) _sbxctr_R='show path gen keys validate mounts ca' ;;
          cred|credential) _sbxctr_R='list install remove set unset enable disable cleanup provision' ;;
          pm|podman) _sbxctr_R='up ps stop start down proxy-restart' ;;
        esac
      fi ;;
  esac
  return 0
}
